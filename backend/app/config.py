from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env", env_file_encoding="utf-8", extra="ignore"
    )

    app_name: str = "SaIyDD Backend"
    app_version: str = "0.1.0"
    environment: str = "development"
    database_url: str = "sqlite:///./saiydd.db"
    cors_origins: str = "http://localhost:5174,http://localhost:8081"
    jwt_secret: str
    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 60
    allow_public_registration: bool = True
    registration_invite_token: str = ""
    rate_limit_storage_uri: str = "memory://"
    session_retention_days: int = Field(default=90, ge=1)
    log_level: str = "INFO"

    @property
    def cors_origins_list(self) -> list[str]:
        return [
            origin.strip()
            for origin in self.cors_origins.split(",")
            if origin.strip()
        ]


settings = Settings()
