"""CLI administrativa para provisionar cuentas (tutor, service, admin)."""

import argparse
import getpass
import sys

from sqlmodel import Session

from app.auth import hash_password
from app.config import settings
from app.database import engine, init_db
from app.repositories import create_tutor, purge_expired_sessions, tutor_exists
from app.schemas import TutorCreate

VALID_ROLES = ("tutor", "service", "admin")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Utilidad administrativa SaIyDD")
    sub = parser.add_subparsers(dest="command", required=True)

    create_cmd = sub.add_parser("create-user", help="Crear cuenta de tutor, servicio o admin")
    create_cmd.add_argument("--email", required=True)
    create_cmd.add_argument("--name", required=True)
    create_cmd.add_argument("--role", choices=VALID_ROLES, default="service")
    create_cmd.add_argument("--password", default=None)

    prune_cmd = sub.add_parser(
        "prune-sessions",
        help="Purgar sesiones educativas que excedan el periodo de retención (COPPA)",
    )
    prune_cmd.add_argument(
        "--days",
        type=int,
        default=settings.session_retention_days,
        help="Días de retención (por defecto SESSION_RETENTION_DAYS)",
    )

    args = parser.parse_args(argv)
    if args.command == "create-user":
        password = args.password or getpass.getpass("Contraseña: ")
        payload = TutorCreate(
            email=args.email,
            display_name=args.name,
            password=password,
        )
        init_db()
        with Session(engine) as session:
            if tutor_exists(session, payload.email):
                print(f"Error: ya existe un usuario con email {payload.email}", file=sys.stderr)
                return 1
            created = create_tutor(
                session,
                payload,
                hash_password(payload.password),
                role=args.role,
            )
            print(f"Usuario creado: id={created.id} email={created.email} role={created.role}")
    elif args.command == "prune-sessions":
        if args.days < 1:
            print("Error: --days debe ser >= 1", file=sys.stderr)
            return 1
        init_db()
        with Session(engine) as session:
            deleted = purge_expired_sessions(session, args.days)
            print(f"Sesiones eliminadas: {deleted} (retención={args.days} días)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
