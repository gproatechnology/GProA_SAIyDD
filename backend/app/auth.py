from datetime import datetime, timedelta, timezone

import bcrypt
import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import OAuth2PasswordBearer
from sqlmodel import Session

from app.config import settings
from app.database import get_session
from app.models import TutorModel
from app.repositories import get_tutor

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login", auto_error=False)


def hash_password(password: str) -> str:
    return bcrypt.hashpw(password.encode("utf-8"), bcrypt.gensalt()).decode("utf-8")


def verify_password(password: str, password_hash: str) -> bool:
    try:
        return bcrypt.checkpw(
            password.encode("utf-8"), password_hash.encode("utf-8")
        )
    except (TypeError, ValueError):
        return False


def create_access_token(tutor_id: str, role: str = "tutor") -> str:
    now = datetime.now(timezone.utc)
    payload = {
        "sub": tutor_id,
        "role": role,
        "iat": now,
        "exp": now + timedelta(minutes=settings.access_token_expire_minutes),
    }
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_algorithm)


def decode_access_token(token: str) -> dict:
    try:
        return jwt.decode(
            token, settings.jwt_secret, algorithms=[settings.jwt_algorithm]
        )
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="Token expirado"
        )
    except jwt.InvalidTokenError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="Token inválido"
        )


TUTOR_ROLES = frozenset({"tutor", "admin"})
SESSION_ACCESS_ROLES = frozenset({"tutor", "service", "admin"})
ADMIN_ROLES = frozenset({"admin"})


def _require_roles(
    allowed_roles: frozenset[str],
    token: str | None,
    session: Session,
) -> TutorModel:
    if token is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Se requiere autenticación",
        )
    payload = decode_access_token(token)
    if payload.get("role") not in allowed_roles:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Acceso denegado: permisos insuficientes",
        )
    tutor = get_tutor(session, payload.get("sub") or "")
    if tutor is None or tutor.role not in allowed_roles:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="Token inválido"
        )
    return tutor


def require_tutor(
    token: str | None = Depends(oauth2_scheme),
    session: Session = Depends(get_session),
) -> TutorModel:
    return _require_roles(TUTOR_ROLES, token, session)


def require_tutor_or_service(
    token: str | None = Depends(oauth2_scheme),
    session: Session = Depends(get_session),
) -> TutorModel:
    return _require_roles(SESSION_ACCESS_ROLES, token, session)


def require_admin(
    token: str | None = Depends(oauth2_scheme),
    session: Session = Depends(get_session),
) -> TutorModel:
    return _require_roles(ADMIN_ROLES, token, session)
