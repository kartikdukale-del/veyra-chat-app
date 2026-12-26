from pydantic import BaseModel, ConfigDict, EmailStr, Field, field_validator


def _normalize_email_field(v: object) -> object:
    return v.strip().lower() if isinstance(v, str) else v


class UserCreate(BaseModel):
    full_name: str = Field(min_length=2, max_length=100)
    email: EmailStr
    password: str = Field(min_length=6, max_length=72)

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return _normalize_email_field(v)


class UserUpdate(BaseModel):
    full_name: str | None = Field(default=None, min_length=2, max_length=100)
    username: str | None = Field(
        default=None, min_length=3, max_length=30, pattern=r"^[a-zA-Z0-9_]+$"
    )
    email: EmailStr | None = None
    about: str | None = Field(default=None, max_length=255)

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return _normalize_email_field(v)


class UserResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    full_name: str
    username: str | None = None
    email: EmailStr
    about: str | None = "Available"
    avatar_url: str | None = None
    is_verified: bool = True


class PrivacySettingsUpdate(BaseModel):
    last_seen_visibility: str | None = Field(
        default=None, pattern=r"^(everyone|contacts|nobody)$"
    )
    online_visibility: str | None = Field(
        default=None, pattern=r"^(everyone|contacts|nobody)$"
    )
    notifications_enabled: bool | None = None
    sound_enabled: bool | None = None
    enter_to_send: bool | None = None


class PrivacySettingsResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    last_seen_visibility: str = "everyone"
    online_visibility: str = "everyone"
    notifications_enabled: bool = True
    sound_enabled: bool = True
    enter_to_send: bool = True


class DeviceTokenRequest(BaseModel):
    token: str = Field(min_length=1, max_length=512)
    platform: str = Field(default="android", max_length=32)


class EmailRequest(BaseModel):
    email: EmailStr

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return _normalize_email_field(v)


class OtpVerifyRequest(BaseModel):
    email: EmailStr
    otp: str = Field(min_length=6, max_length=6, pattern=r"^\d{6}$")

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return _normalize_email_field(v)


class ResetPasswordRequest(BaseModel):
    email: EmailStr
    reset_token: str = Field(min_length=16, max_length=255)
    new_password: str = Field(min_length=6, max_length=72)

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return _normalize_email_field(v)
