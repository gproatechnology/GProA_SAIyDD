"""Esquema inicial de SaIyDD (tutors, children, activities, sessions).

Revision ID: 0001_initial_schema
Revises:
Create Date: 2026-11-26 00:00:00
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


revision: str = "0001_initial_schema"
down_revision: Union[str, Sequence[str], None] = None
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "tutors",
        sa.Column("id", sa.String(), nullable=False),
        sa.Column("email", sa.String(), nullable=False),
        sa.Column("display_name", sa.String(), nullable=False),
        sa.Column("role", sa.String(), nullable=False, server_default="tutor"),
        sa.Column("password_hash", sa.String(), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_tutors_email", "tutors", ["email"], unique=True)

    op.create_table(
        "children",
        sa.Column("id", sa.String(), nullable=False),
        sa.Column("tutor_id", sa.String(), nullable=True),
        sa.Column("name", sa.String(), nullable=False),
        sa.Column("avatar", sa.String(), nullable=False),
        sa.Column("preferences", sa.JSON(), nullable=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_children_name", "children", ["name"], unique=False)
    op.create_index("ix_children_tutor_id", "children", ["tutor_id"], unique=False)

    op.create_table(
        "activities",
        sa.Column("id", sa.String(), nullable=False),
        sa.Column("title", sa.String(), nullable=False),
        sa.Column(
            "type",
            sa.Enum("listening", "visual", "memory", name="activitytype"),
            nullable=False,
        ),
        sa.Column("category", sa.String(), nullable=False),
        sa.Column("difficulty", sa.String(), nullable=False),
        sa.Column("duration_seconds", sa.Integer(), nullable=False),
        sa.Column("prompts", sa.JSON(), nullable=True),
        sa.Column("options", sa.JSON(), nullable=True),
        sa.Column("audio_assets", sa.JSON(), nullable=True),
        sa.PrimaryKeyConstraint("id"),
    )

    op.create_table(
        "sessions",
        sa.Column("id", sa.String(), nullable=False),
        sa.Column("child_id", sa.String(), nullable=False),
        sa.Column("activity_id", sa.String(), nullable=False),
        sa.Column("score", sa.Integer(), nullable=False),
        sa.Column("duration_seconds", sa.Integer(), nullable=False),
        sa.Column("interactions", sa.JSON(), nullable=True),
        sa.Column("started_at", sa.DateTime(), nullable=False),
        sa.Column("finished_at", sa.DateTime(), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_sessions_child_id", "sessions", ["child_id"], unique=False)
    op.create_index("ix_sessions_activity_id", "sessions", ["activity_id"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_sessions_activity_id", table_name="sessions")
    op.drop_index("ix_sessions_child_id", table_name="sessions")
    op.drop_table("sessions")
    op.drop_table("activities")
    op.drop_index("ix_children_tutor_id", table_name="children")
    op.drop_index("ix_children_name", table_name="children")
    op.drop_table("children")
    op.drop_index("ix_tutors_email", table_name="tutors")
    op.drop_table("tutors")
    sa.Enum("listening", "visual", "memory", name="activitytype").drop(
        op.get_bind(), checkfirst=True
    )
