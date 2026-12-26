from pydantic import BaseModel, EmailStr, field_validator


class UserLogin(BaseModel):
    email: EmailStr
    password: str

    @field_validator("email", mode="before")
    @classmethod
    def _clean_email(cls, v: object) -> object:
        return v.strip().lower() if isinstance(v, str) else v