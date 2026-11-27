from contextlib import asynccontextmanager
import logging
import secrets
import time
import uuid

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, status
from fastapi.middleware.cors import CORSMiddleware
from slowapi import Limiter
from slowapi.util import get_remote_address
from sqlmodel import Session

from app.auth import (
    create_access_token,
    hash_password,
    require_admin,
    require_tutor,
    require_tutor_or_service,
    verify_password,
)
from app.config import settings
from app.database import engine, get_session, init_db
from app.errors import register_error_handlers
from app.logging_config import configure_logging
from app.models import ChildModel, TutorModel
from app.repositories import (
    activity_exists,
    create_child,
    create_session,
    create_tutor,
    delete_child_data,
    get_child_model,
    get_progress,
    get_tutor_by_email,
    list_activities,
    list_sessions_by_child,
    purge_expired_sessions,
    to_child_profile,
    tutor_exists,
)
from app.seed import seed_activities
from app.schemas import (
    ActivityPublic,
    ChildProfile,
    ChildProfileCreate,
    HealthStatus,
    LoginRequest,
    ProgressReport,
    SessionRecord,
    SessionRecordCreate,
    TokenResponse,
    TutorCreate,
    TutorPublic,
)

configure_logging(settings.log_level)
logger = logging.getLogger("saiydd.api")

limiter = Limiter(
    key_func=get_remote_address,
    storage_uri=settings.rate_limit_storage_uri,
)


@asynccontextmanager
async def lifespan(_: FastAPI):
    if not settings.jwt_secret or settings.jwt_secret in {
        "dev-secret-cambiar-en-produccion",
        "cambia-este-valor-en-produccion",
    }:
        raise RuntimeError("JWT_SECRET must be set to a strong, non-default value")
    if settings.environment != "development":
        if len(settings.jwt_secret) < 32:
            raise RuntimeError(
                "JWT_SECRET must be at least 32 characters in production"
            )
        if any(
            "localhost" in o or "127.0.0.1" in o
            for o in settings.cors_origins_list
        ):
            raise RuntimeError("CORS_ORIGINS must not use localhost in production")
        if (
            settings.allow_public_registration
            and not settings.registration_invite_token
        ):
            raise RuntimeError(
                "In production, set ALLOW_PUBLIC_REGISTRATION=false or configure REGISTRATION_INVITE_TOKEN"
            )
        if not settings.rate_limit_storage_uri.startswith(
            ("redis://", "rediss://")
        ):
            raise RuntimeError(
                "RATE_LIMIT_STORAGE_URI must use Redis (redis:// or rediss://) in production"
            )
    init_db()
    with Session(engine) as session:
        seed_activities(session)
    yield


def _require_child_access(
    session: Session, child_id: str, actor: TutorModel
) -> ChildModel:
    child = get_child_model(session, child_id)
    if child is None:
        raise HTTPException(status_code=404, detail="Niño no encontrado")
    if actor.role in {"service", "admin"}:
        return child
    if child.tutor_id is None and settings.environment == "development":
        return child
    if child.tutor_id != actor.id:
        raise HTTPException(
            status_code=403, detail="Acceso denegado a este perfil"
        )
    return child


app = FastAPI(
    title=settings.app_name,
    version=settings.app_version,
    description="API del Sistema de Aprendizaje Inclusivo (SaIyDD).",
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins_list,
    allow_credentials=True,
    allow_methods=["GET", "POST", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type"],
)
app.state.limiter = limiter
register_error_handlers(app)


@app.middleware("http")
async def request_logging_middleware(request: Request, call_next):
    request_id = request.headers.get("X-Request-ID") or uuid.uuid4().hex[:12]
    started = time.perf_counter()
    response = await call_next(request)
    duration_ms = round((time.perf_counter() - started) * 1000, 2)
    response.headers["X-Request-ID"] = request_id
    logger.info(
        "HTTP request",
        extra={
            "request_id": request_id,
            "method": request.method,
            "path": request.url.path,
            "status_code": response.status_code,
            "duration_ms": duration_ms,
        },
    )
    return response


@app.get("/api/health", response_model=HealthStatus, tags=["meta"])
def health() -> HealthStatus:
    return HealthStatus(status="ok", version=settings.app_version)


@app.get("/api/activities", response_model=list[ActivityPublic], tags=["actividades"])
def list_activities_endpoint(
    session: Session = Depends(get_session),
) -> list[ActivityPublic]:
    return [
        ActivityPublic(
            id=item.id,
            title=item.title,
            type=item.type,
            category=item.category,
            difficulty=item.difficulty,
            duration_seconds=item.duration_seconds,
            prompts=item.prompts,
            options=item.options,
            audio_assets=item.audio_assets,
        )
        for item in list_activities(session)
    ]


@app.post(
    "/api/children",
    response_model=ChildProfile,
    status_code=status.HTTP_201_CREATED,
    tags=["niños"],
)
def create_child_endpoint(
    data: ChildProfileCreate,
    tutor: TutorModel = Depends(require_tutor),
    session: Session = Depends(get_session),
) -> ChildProfile:
    return create_child(session, data, tutor_id=tutor.id)


@app.get("/api/children/{child_id}", response_model=ChildProfile, tags=["niños"])
def get_child_endpoint(
    child_id: str,
    actor: TutorModel = Depends(require_tutor_or_service),
    session: Session = Depends(get_session),
) -> ChildProfile:
    child = _require_child_access(session, child_id, actor)
    return to_child_profile(child)


@app.post(
    "/api/sessions",
    response_model=SessionRecord,
    status_code=status.HTTP_201_CREATED,
    tags=["sesiones"],
)
def create_session_endpoint(
    data: SessionRecordCreate,
    actor: TutorModel = Depends(require_tutor_or_service),
    session: Session = Depends(get_session),
) -> SessionRecord:
    _require_child_access(session, data.child_id, actor)
    if not activity_exists(session, data.activity_id):
        raise HTTPException(status_code=404, detail="Actividad no encontrada")
    return create_session(session, data)


@app.get(
    "/api/children/{child_id}/progress",
    response_model=ProgressReport,
    tags=["progreso"],
)
def get_progress_endpoint(
    child_id: str,
    actor: TutorModel = Depends(require_tutor_or_service),
    session: Session = Depends(get_session),
) -> ProgressReport:
    _require_child_access(session, child_id, actor)
    return get_progress(session, child_id)


@app.get(
    "/api/children/{child_id}/sessions",
    response_model=list[SessionRecord],
    tags=["sesiones"],
)
def list_sessions_endpoint(
    child_id: str,
    actor: TutorModel = Depends(require_tutor_or_service),
    session: Session = Depends(get_session),
) -> list[SessionRecord]:
    _require_child_access(session, child_id, actor)
    return list_sessions_by_child(session, child_id)


@app.delete(
    "/api/children/{child_id}",
    response_model=dict,
    tags=["niños"],
)
def delete_child_endpoint(
    child_id: str,
    tutor: TutorModel = Depends(require_tutor),
    session: Session = Depends(get_session),
) -> dict:
    _require_child_access(session, child_id, tutor)
    delete_child_data(session, child_id)
    return {"message": "Datos del niño borrados completamente"}


@app.post(
    "/api/maintenance/prune-sessions",
    response_model=dict,
    tags=["mantenimiento"],
)
def prune_sessions_endpoint(
    retention_days: int | None = Query(default=None, ge=1),
    _: TutorModel = Depends(require_admin),
    session: Session = Depends(get_session),
) -> dict:
    days = (
        retention_days
        if retention_days is not None
        else settings.session_retention_days
    )
    deleted = purge_expired_sessions(session, days)
    return {"deletedSessions": deleted, "retentionDays": days}


@app.post(
    "/api/auth/register",
    response_model=TutorPublic,
    status_code=status.HTTP_201_CREATED,
    tags=["auth"],
)
@limiter.limit("5/hour")
def register_endpoint(
    request: Request,
    data: TutorCreate,
    x_registration_token: str | None = Header(
        default=None, alias="X-Registration-Token"
    ),
    session: Session = Depends(get_session),
) -> TutorPublic:
    if settings.registration_invite_token:
        if not x_registration_token or not secrets.compare_digest(
            x_registration_token, settings.registration_invite_token
        ):
            raise HTTPException(
                status_code=403, detail="Token de registro inválido"
            )
    elif (
        settings.environment != "development"
        and not settings.allow_public_registration
    ):
        raise HTTPException(
            status_code=403,
            detail="El registro público está deshabilitado en producción",
        )
    if tutor_exists(session, data.email):
        logger.warning("Intento de registro con correo ya existente")
        raise HTTPException(
            status_code=409, detail="No se pudo completar el registro"
        )
    return create_tutor(
        session, data, hash_password(data.password), role="tutor"
    )


@app.post("/api/auth/login", response_model=TokenResponse, tags=["auth"])
@limiter.limit("30/minute")
def login_endpoint(
    request: Request,
    data: LoginRequest,
    session: Session = Depends(get_session),
) -> TokenResponse:
    tutor = get_tutor_by_email(session, data.email)
    if tutor is None or not verify_password(data.password, tutor.password_hash):
        raise HTTPException(status_code=401, detail="Credenciales inválidas")
    token = create_access_token(tutor.id, role=tutor.role)
    return TokenResponse(
        access_token=token,
        expires_in=settings.access_token_expire_minutes * 60,
    )
