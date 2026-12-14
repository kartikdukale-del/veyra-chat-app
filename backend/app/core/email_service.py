import os
import re
import smtplib
import ssl
import logging
from email.message import EmailMessage

_EMAIL_PATTERN = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
logger = logging.getLogger(__name__)

class EmailDeliveryError(Exception):
    """Raised when an email fails to send via Brevo SMTP."""


def _get_smtp_config() -> dict:
    host = os.getenv("SMTP_HOST", "smtp-relay.brevo.com").strip()
    port_raw = os.getenv("SMTP_PORT", "587").strip()
    login = os.getenv("SMTP_LOGIN", "").strip()
    password = os.getenv("SMTP_PASSWORD", "").strip()
    from_email = os.getenv("SMTP_FROM_EMAIL", "").strip()
    from_name = os.getenv("SMTP_FROM_NAME", "Veyra").strip() or "Veyra"
    use_tls = os.getenv("SMTP_USE_TLS", "true").strip().lower() != "false"

    if not host or not login or not password or not from_email:
        raise EmailDeliveryError(
            "Email service is not configured. Missing SMTP environment variables."
        )

    if (
        not _EMAIL_PATTERN.match(from_email)
        or "\r" in from_name
        or "\n" in from_name
    ):
        raise EmailDeliveryError("Invalid SMTP_FROM_EMAIL configuration.")

    try:
        port = int(port_raw)
        if port <= 0 or port > 65535:
            raise ValueError
    except ValueError as exc:
        raise EmailDeliveryError("Invalid SMTP_PORT configuration.") from exc

    return {
        "host": host,
        "port": port,
        "login": login,
        "password": password,
        "from_email": from_email,
        "from_name": from_name,
        "use_tls": use_tls,
    }


def _build_otp_html(title: str, intro: str, otp: str) -> str:
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{title}</title>
</head>
<body style="margin:0;padding:0;background-color:#F5F6F8;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#172033;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="padding:32px 16px;">
    <tr>
      <td align="center">
        <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:480px;background-color:#FFFFFF;border-radius:12px;border:1px solid #E9EAEC;padding:32px;">
          <tr>
            <td style="padding-bottom:20px;">
              <span style="font-size:24px;font-weight:700;color:#2563EB;letter-spacing:-0.3px;">Veyra</span>
            </td>
          </tr>
          <tr>
            <td style="font-size:20px;font-weight:700;color:#172033;padding-bottom:10px;">
              {title}
            </td>
          </tr>
          <tr>
            <td style="font-size:14px;line-height:1.6;color:#4A5568;padding-bottom:24px;">
              {intro}
            </td>
          </tr>
          <tr>
            <td align="center" style="padding:18px 24px;background-color:#EDF3FF;border-radius:10px;border:1px solid #D6E4FF;">
              <span style="font-size:32px;font-weight:700;letter-spacing:8px;color:#2563EB;font-family:'Courier New',Courier,monospace;">
                {otp}
              </span>
            </td>
          </tr>
          <tr>
            <td style="font-size:13px;line-height:1.5;color:#4A5568;padding-top:20px;">
              This verification code will expire in <strong>60 seconds</strong>.
            </td>
          </tr>
          <tr>
            <td style="font-size:12px;line-height:1.5;color:#747980;padding-top:14px;border-top:1px solid #E9EAEC;margin-top:20px;">
              <strong>Security Notice:</strong> Never share this code with anyone. Veyra support will never ask you for your verification code. If you did not request this, you can safely ignore this email.
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>"""


def send_otp_email(to_email: str, otp: str, purpose: str) -> None:
    """Send a 6-digit OTP email via Brevo SMTP with STARTTLS."""
    cfg = _get_smtp_config()

    if purpose == "registration":
        subject = "Veyra – Verify Your Email Address"
        title = "Verify Your Email"
        intro = (
            "Welcome to Veyra! Enter the 6-digit verification code below to "
            "verify your email address and activate your account."
        )
    else:
        subject = "Veyra – Password Reset Code"
        title = "Reset Your Password"
        intro = (
            "We received a request to reset your Veyra account password. "
            "Enter the 6-digit verification code below to continue."
        )

    plain_text = (
        f"Veyra - {title}\n\n"
        f"{intro}\n\n"
        f"Your 6-digit code: {otp}\n\n"
        "This code will expire in 60 seconds.\n"
        "Security Warning: Do not share this code with anyone."
    )

    msg = EmailMessage()
    msg["Subject"] = subject
    msg["From"] = f"{cfg['from_name']} <{cfg['from_email']}>"
    msg["To"] = to_email
    msg.set_content(plain_text)
    msg.add_alternative(_build_otp_html(title, intro, otp), subtype="html")

    try:
        with smtplib.SMTP(cfg["host"], cfg["port"], timeout=15) as server:
            server.ehlo()
            if cfg["use_tls"]:
                server.starttls(context=ssl.create_default_context())
                server.ehlo()
            server.login(cfg["login"], cfg["password"])
            server.send_message(msg)
    except smtplib.SMTPAuthenticationError as exc:
        logger.exception("Brevo SMTP authentication failed")
        raise EmailDeliveryError(
            "Email service authentication failed. Please try again later."
        ) from exc

    except (smtplib.SMTPException, OSError) as exc:
        logger.exception("Brevo SMTP email delivery failed")
        raise EmailDeliveryError(
            "Unable to deliver verification email. Please try again later."
        ) from exc