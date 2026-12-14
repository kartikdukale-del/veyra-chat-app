from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy.orm import Session

from ..core.database import get_db
from ..core.security import get_current_user
from ..model.user_model import UserModel
from ..schema.login_schema import UserLogin
from ..schema.user_schema import (
    EmailRequest,
    OtpVerifyRequest,
    ResetPasswordRequest,
    UserCreate,
    UserResponse,
    UserUpdate,
)
from ..service.otp_service import (
    request_password_reset_otp,
    request_registration_otp,
    resend_registration_otp,
    reset_password,
    verify_password_reset_otp,
    verify_registration_otp,
)
from ..service.user_service import (
    get_all_users,
    login_user,
    update_user_profile,
)

router = APIRouter(prefix="/users", tags=["Users"])


def _get_client_ip(request: Request) -> str | None:
    forwarded_for = request.headers.get("x-forwarded-for")
    if forwarded_for:
        return forwarded_for.split(",")[0].strip()[:64]
    if request.client:
        return request.client.host[:64]
    return None


@router.post(
    "/register/request-otp",
    status_code=status.HTTP_200_OK,
)
def register_request_otp(
    user: UserCreate, request: Request, db: Session = Depends(get_db)
):
    return request_registration_otp(user, db, ip_address=_get_client_ip(request))


@router.post(
    "/register/verify-otp",
    status_code=status.HTTP_201_CREATED,
)
def register_verify_otp(
    payload: OtpVerifyRequest, db: Session = Depends(get_db)
):
    return verify_registration_otp(payload.email, payload.otp, db)


@router.post(
    "/register/resend-otp",
    status_code=status.HTTP_200_OK,
)
def register_resend_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return resend_registration_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post(
    "/signup",
    status_code=status.HTTP_200_OK,
)
def signup(user: UserCreate, request: Request, db: Session = Depends(get_db)):
    # Do not create verified accounts without OTP verification
    return request_registration_otp(user, db, ip_address=_get_client_ip(request))


@router.post("/login")
def login(user: UserLogin, db: Session = Depends(get_db)):
    token, err = login_user(
        email=user.email,
        password=user.password,
        db=db,
    )
    if err == "UNVERIFIED":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email address before logging in.",
        )
    if token is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password",
        )
    return token


@router.post(
    "/forgot-password/request-otp",
    status_code=status.HTTP_200_OK,
)
def forgot_password_request_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return request_password_reset_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post(
    "/forgot-password/verify-otp",
    status_code=status.HTTP_200_OK,
)
def forgot_password_verify_otp(
    payload: OtpVerifyRequest, db: Session = Depends(get_db)
):
    return verify_password_reset_otp(payload.email, payload.otp, db)


@router.post(
    "/forgot-password/resend-otp",
    status_code=status.HTTP_200_OK,
)
def forgot_password_resend_otp(
    payload: EmailRequest, request: Request, db: Session = Depends(get_db)
):
    return request_password_reset_otp(
        payload.email, db, ip_address=_get_client_ip(request)
    )


@router.post(
    "/forgot-password/reset",
    status_code=status.HTTP_200_OK,
)
def forgot_password_reset(
    payload: ResetPasswordRequest, db: Session = Depends(get_db)
):
    return reset_password(
        payload.email, payload.reset_token, payload.new_password, db
    )


@router.get("/", response_model=list[UserResponse])
def get_users(
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    return get_all_users(current_user, db)


@router.get("/me", response_model=UserResponse)
def get_my_profile(
    current_user: UserModel = Depends(get_current_user),
):
    return current_user


@router.patch("/me", response_model=UserResponse)
def update_my_profile(
    payload: UserUpdate,
    db: Session = Depends(get_db),
    current_user: UserModel = Depends(get_current_user),
):
    updated_user, err = update_user_profile(current_user, payload, db)
    if err:
        code = (
            status.HTTP_409_CONFLICT
            if "already" in err.lower()
            else status.HTTP_400_BAD_REQUEST
        )
        raise HTTPException(status_code=code, detail=err)
    return updated_user
