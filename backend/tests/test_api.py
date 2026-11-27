from datetime import datetime, timedelta, timezone
import json
import logging
import os
import uuid

import jwt
import pytest
from fastapi.testclient import TestClient
from sqlmodel import Session

from app.auth import hash_password
from app.config import settings
from app.database import engine
from app.logging_config import JsonFormatter
from app.main import app, limiter
from app.models import SessionModel
from app.repositories import create_tutor
from app.schemas import TutorCreate


@pytest.fixture(scope="module")
def client():
    settings.jwt_secret = "test-secret-not-default"
    with TestClient(app) as c:
        yield c


@pytest.fixture(autouse=True)
def _reset_rate_limits():
    limiter.reset()
    yield
    limiter.reset()


def unique_email() -> str:
    return f"tutor-{uuid.uuid4().hex[:10]}@test.local"


def register(client, email, password=os.getenv("TEST_PASSWORD", "supersegura123")):
    return client.post(
        "/api/auth/register",
        json={
            "email": email,
            "display_name": "Tutor Prueba",
            "password": password,
        },
    )


def login(client, email, password=os.getenv("TEST_PASSWORD", "supersegura123")):
    return client.post(
        "/api/auth/login", json={"email": email, "password": password}
    )


def auth_headers(client, email):
    register(client, email)
    resp = login(client, email)
    assert resp.status_code == 200
    return {"Authorization": f"Bearer {resp.json()['accessToken']}"}


def mint_token(subject, role):
    now = datetime.now(timezone.utc)
    return jwt.encode(
        {
            "sub": subject,
            "role": role,
            "iat": now,
            "exp": now + timedelta(minutes=5),
        },
        settings.jwt_secret,
        algorithm=settings.jwt_algorithm,
    )


def test_health(client):
    resp = client.get("/api/health")
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["version"] == settings.app_version


def test_activities_are_public(client):
    resp = client.get("/api/activities")
    assert resp.status_code == 200
    body = resp.json()
    assert len(body) == 4
    assert all("prompts" in item for item in body)


def test_protected_route_requires_token(client):
    resp = client.post(
        "/api/children", json={"name": "Luna", "avatar": "estelar"}
    )
    assert resp.status_code == 401
    assert resp.json()["error"]["code"] == 401


def test_register_creates_tutor(client):
    email = unique_email()
    resp = register(client, email)
    assert resp.status_code == 201
    body = resp.json()
    assert body["id"].startswith("tutor_")
    assert body["email"] == email
    assert "passwordHash" not in body


def test_register_duplicate_conflicts(client):
    email = unique_email()
    assert register(client, email).status_code == 201
    resp = register(client, email)
    assert resp.status_code == 409
    assert resp.json()["error"]["code"] == 409


def test_login_rejects_wrong_password(client):
    email = unique_email()
    register(client, email)
    resp = login(client, email, password="incorrecta")
    assert resp.status_code == 401


def test_login_returns_token(client):
    email = unique_email()
    register(client, email)
    resp = login(client, email)
    assert resp.status_code == 200
    body = resp.json()
    assert body["tokenType"] == "bearer"
    assert body["expiresIn"] == settings.access_token_expire_minutes * 60
    assert body["accessToken"]


def test_invalid_token_is_rejected(client):
    resp = client.get(
        "/api/children/child_nope",
        headers={"Authorization": "Bearer not-a-jwt"},
    )
    assert resp.status_code == 401


def test_unknown_subject_is_rejected(client):
    token = mint_token("tutor_unknown", "tutor")
    resp = client.get(
        "/api/children/child_nope",
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 401


def test_non_tutor_role_is_forbidden(client):
    email = unique_email()
    register(client, email)
    token = mint_token("whatever", "student")
    resp = client.post(
        "/api/children",
        json={"name": "Luna", "avatar": "estelar"},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 403
    assert resp.json()["error"]["code"] == 403


def test_child_flow_with_token(client):
    email = unique_email()
    headers = auth_headers(client, email)
    resp = client.post(
        "/api/children",
        json={"name": "Luna", "avatar": "estelar"},
        headers=headers,
    )
    assert resp.status_code == 201
    child_id = resp.json()["id"]

    got = client.get(f"/api/children/{child_id}", headers=headers)
    assert got.status_code == 200
    assert got.json()["name"] == "Luna"

    missing = client.get("/api/children/child_nope", headers=headers)
    assert missing.status_code == 404


def test_delete_child_removes_profile_and_sessions(client):
    email = unique_email()
    headers = auth_headers(client, email)

    child = client.post(
        "/api/children",
        json={"name": "Luna", "avatar": "estelar"},
        headers=headers,
    ).json()
    child_id = child["id"]

    client.post(
        "/api/sessions",
        json={
            "childId": child_id,
            "activityId": "act_001",
            "score": 80,
            "durationSeconds": 120,
            "interactions": [
                {
                    "promptIndex": 0,
                    "selectedIndex": 1,
                    "correct": True,
                    "responseTimeMs": 3500,
                }
            ],
        },
        headers=headers,
    )

    # Borrar datos del niño
    resp = client.delete(f"/api/children/{child_id}", headers=headers)
    assert resp.status_code == 200
    assert resp.json()["message"] == "Datos del niño borrados completamente"

    # Perfil ya no existe
    got = client.get(f"/api/children/{child_id}", headers=headers)
    assert got.status_code == 404

    # Progreso ya no existe
    prog = client.get(f"/api/children/{child_id}/progress", headers=headers)
    assert prog.status_code == 404


def test_delete_child_nonexistent_returns_404(client):
    email = unique_email()
    headers = auth_headers(client, email)

    resp = client.delete("/api/children/child_nope", headers=headers)
    assert resp.status_code == 404


def test_session_flow_with_token(client):
    email = unique_email()
    headers = auth_headers(client, email)
    child = client.post(
        "/api/children",
        json={"name": "Luna", "avatar": "estelar"},
        headers=headers,
    ).json()

    resp = client.post(
        "/api/sessions",
        json={
            "childId": child["id"],
            "activityId": "act_001",
            "score": 80,
            "durationSeconds": 120,
            "interactions": [
                {
                    "promptIndex": 0,
                    "selectedIndex": 1,
                    "correct": True,
                    "responseTimeMs": 3500,
                }
            ],
        },
        headers=headers,
    )
    assert resp.status_code == 201
    assert resp.json()["id"].startswith("sess_")

    bad_child = client.post(
        "/api/sessions",
        json={
            "childId": "child_nope",
            "activityId": "act_001",
            "score": 1,
            "durationSeconds": 1,
            "interactions": [],
        },
        headers=headers,
    )
    assert bad_child.status_code == 404

    progress = client.get(
        f"/api/children/{child['id']}/progress", headers=headers
    )
    assert progress.status_code == 200
    body = progress.json()
    assert body["totalSessions"] == 1
    assert body["averageScore"] == 80.0
    assert body["totalSeconds"] == 120


def test_validation_error_is_standardized(client):
    resp = client.post(
        "/api/auth/register",
        json={"email": "bad", "display_name": "X", "password": "short"},
    )
    assert resp.status_code == 422
    assert resp.json()["error"]["code"] == 422
    assert "details" in resp.json()["error"]


def test_register_rate_limit(client):
    statuses = []
    for _ in range(6):
        resp = register(client, unique_email())
        statuses.append(resp.status_code)
        if resp.status_code == 429:
            break
    assert statuses.count(201) == 5
    assert statuses[-1] == 429


def test_child_ownership_enforced(client):
    headers_a = auth_headers(client, unique_email())
    headers_b = auth_headers(client, unique_email())

    child = client.post(
        "/api/children",
        json={"name": "Luna", "avatar": "estelar"},
        headers=headers_a,
    ).json()
    child_id = child["id"]

    assert client.get(f"/api/children/{child_id}", headers=headers_b).status_code == 403
    assert (
        client.get(f"/api/children/{child_id}/progress", headers=headers_b).status_code
        == 403
    )
    assert (
        client.get(f"/api/children/{child_id}/sessions", headers=headers_b).status_code
        == 403
    )
    assert (
        client.post(
            "/api/sessions",
            json={
                "childId": child_id,
                "activityId": "act_001",
                "score": 50,
                "durationSeconds": 60,
                "interactions": [],
            },
            headers=headers_b,
        ).status_code
        == 403
    )
    assert (
        client.delete(f"/api/children/{child_id}", headers=headers_b).status_code
        == 403
    )


def test_service_role_can_record_session_but_cannot_manage_children(client):
    tutor_headers = auth_headers(client, unique_email())
    child_id = client.post(
        "/api/children",
        json={"name": "Sol", "avatar": "robot"},
        headers=tutor_headers,
    ).json()["id"]

    svc_email = unique_email()
    svc_pass = "serviciomuyseguro123"
    with Session(engine) as session:
        create_tutor(
            session,
            TutorCreate(email=svc_email, display_name="Roblox Studio", password=svc_pass),
            hash_password(svc_pass),
            role="service",
        )
    login_resp = login(client, svc_email, password=svc_pass)
    assert login_resp.status_code == 200
    svc_headers = {"Authorization": f"Bearer {login_resp.json()['accessToken']}"}

    sess_resp = client.post(
        "/api/sessions",
        json={
            "childId": child_id,
            "activityId": "act_001",
            "score": 90,
            "durationSeconds": 45,
            "interactions": [],
        },
        headers=svc_headers,
    )
    assert sess_resp.status_code == 201
    assert (
        client.get(f"/api/children/{child_id}/progress", headers=svc_headers).status_code
        == 200
    )

    assert (
        client.post(
            "/api/children",
            json={"name": "Otro", "avatar": "estelar"},
            headers=svc_headers,
        ).status_code
        == 403
    )
    assert (
        client.delete(f"/api/children/{child_id}", headers=svc_headers).status_code
        == 403
    )


def test_cors_preflight_allows_delete(client):
    resp = client.options(
        "/api/children/child_TEST_001",
        headers={
            "Origin": "http://localhost:5174",
            "Access-Control-Request-Method": "DELETE",
            "Access-Control-Request-Headers": "Authorization, Content-Type",
        },
    )
    assert resp.status_code == 200
    allow_methods = resp.headers.get("access-control-allow-methods", "")
    assert "DELETE" in allow_methods


def test_register_guarded_in_production_and_by_invite_token(client, monkeypatch):
    monkeypatch.setattr(settings, "environment", "production")
    monkeypatch.setattr(settings, "allow_public_registration", False)
    monkeypatch.setattr(settings, "registration_invite_token", "")

    blocked = register(client, unique_email())
    assert blocked.status_code == 403

    monkeypatch.setattr(settings, "registration_invite_token", "inv-secreto-123")
    wrong_tok = client.post(
        "/api/auth/register",
        json={
            "email": unique_email(),
            "display_name": "Tutor",
            "password": "supersegura123",
        },
        headers={"X-Registration-Token": "incorrecto"},
    )
    assert wrong_tok.status_code == 403

    ok_tok = client.post(
        "/api/auth/register",
        json={
            "email": unique_email(),
            "display_name": "Tutor",
            "password": "supersegura123",
        },
        headers={"X-Registration-Token": "inv-secreto-123"},
    )
    assert ok_tok.status_code == 201


def test_retention_prune_requires_admin_and_deletes_expired_sessions(client):
    tutor_headers = auth_headers(client, unique_email())
    child_id = client.post(
        "/api/children",
        json={"name": "Estrella", "avatar": "robot"},
        headers=tutor_headers,
    ).json()["id"]

    # Tutor normal no puede ejecutar purga de mantenimiento
    assert (
        client.post(
            "/api/maintenance/prune-sessions", headers=tutor_headers
        ).status_code
        == 403
    )

    old_time = datetime.now(timezone.utc) - timedelta(days=120)
    recent_time = datetime.now(timezone.utc) - timedelta(days=5)
    admin_email = unique_email()
    admin_pass = "adminmuyseguro123"
    with Session(engine) as session:
        session.add(
            SessionModel(
                id="sess_old_test",
                child_id=child_id,
                activity_id="act_001",
                score=70,
                duration_seconds=30,
                interactions=[],
                started_at=old_time,
                finished_at=old_time,
            )
        )
        session.add(
            SessionModel(
                id="sess_recent_test",
                child_id=child_id,
                activity_id="act_001",
                score=95,
                duration_seconds=40,
                interactions=[],
                started_at=recent_time,
                finished_at=recent_time,
            )
        )
        session.commit()
        create_tutor(
            session,
            TutorCreate(email=admin_email, display_name="Admin", password=admin_pass),
            hash_password(admin_pass),
            role="admin",
        )

    admin_login = login(client, admin_email, password=admin_pass)
    assert admin_login.status_code == 200
    admin_headers = {"Authorization": f"Bearer {admin_login.json()['accessToken']}"}

    prune_resp = client.post(
        "/api/maintenance/prune-sessions?retention_days=90", headers=admin_headers
    )
    assert prune_resp.status_code == 200
    body = prune_resp.json()
    assert body["deletedSessions"] >= 1
    assert body["retentionDays"] == 90

    remaining = client.get(
        f"/api/children/{child_id}/sessions", headers=tutor_headers
    ).json()
    remaining_ids = [s["id"] for s in remaining]
    assert "sess_recent_test" in remaining_ids
    assert "sess_old_test" not in remaining_ids


def test_request_id_header_and_json_formatter(client):
    resp = client.get("/api/health", headers={"X-Request-ID": "req-123"})
    assert resp.status_code == 200
    assert resp.headers.get("X-Request-ID") == "req-123"

    auto_resp = client.get("/api/health")
    assert auto_resp.headers.get("X-Request-ID")

    formatter = JsonFormatter()
    record = logging.LogRecord(
        name="saiydd.test",
        level=logging.INFO,
        pathname=__file__,
        lineno=1,
        msg="evento",
        args=(),
        exc_info=None,
    )
    record.request_id = "req-123"
    parsed = json.loads(formatter.format(record))
    assert parsed["level"] == "INFO"
    assert parsed["message"] == "evento"
    assert parsed["request_id"] == "req-123"
