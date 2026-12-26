import json
import logging
import os
import re
import smtplib
import ssl
import urllib.error
import urllib.parse
import urllib.request
from email.message import EmailMessage

import dns.exception
import dns.resolver
from email_validator import EmailNotValidError, validate_email as _ev_validate_email

_STRICT_LOCAL_RE = re.compile(r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+$")
_STRICT_LABEL_RE = re.compile(r"^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$")
_STRICT_TLD_RE = re.compile(r"^[a-zA-Z]{2,24}$")
logger = logging.getLogger(__name__)

# Common typo -> intended email domain mapping (covers parked typosquatting domains like gmil.com)
COMMON_DOMAIN_TYPOS: dict[str, str] = {
    "gmil.com": "gmail.com",
    "gmial.com": "gmail.com",
    "gmai.com": "gmail.com",
    "gmal.com": "gmail.com",
    "gmsil.com": "gmail.com",
    "gnail.com": "gmail.com",
    "gmaill.com": "gmail.com",
    "gamil.com": "gmail.com",
    "gimail.com": "gmail.com",
    "gmaul.com": "gmail.com",
    "gemail.com": "gmail.com",
    "gmaio.com": "gmail.com",
    "gmail.con": "gmail.com",
    "gmail.cmo": "gmail.com",
    "gmail.cm": "gmail.com",
    "gmail.co": "gmail.com",
    "gmail.om": "gmail.com",
    "gmail.ocm": "gmail.com",
    "gmail.comm": "gmail.com",
    "gmail.cpm": "gmail.com",
    "yaho.com": "yahoo.com",
    "yahooo.com": "yahoo.com",
    "yhaoo.com": "yahoo.com",
    "yhoo.com": "yahoo.com",
    "yaoo.com": "yahoo.com",
    "yahoo.con": "yahoo.com",
    "yahoo.cmo": "yahoo.com",
    "yahoo.cm": "yahoo.com",
    "ymail.con": "ymail.com",
    "outlok.com": "outlook.com",
    "outllok.com": "outlook.com",
    "outloo.com": "outlook.com",
    "outook.com": "outlook.com",
    "outlook.con": "outlook.com",
    "outlook.cm": "outlook.com",
    "hotmal.com": "hotmail.com",
    "hotmai.com": "hotmail.com",
    "hotmial.com": "hotmail.com",
    "hotmil.com": "hotmail.com",
    "hotmaill.com": "hotmail.com",
    "hotmail.con": "hotmail.com",
    "hotmail.cm": "hotmail.com",
    "icloud.con": "icloud.com",
    "icoud.com": "icloud.com",
    "iclod.com": "icloud.com",
    "icloud.cm": "icloud.com",
    "proton.con": "proton.me",
    "protonmail.con": "protonmail.com",
    "protonmai.com": "protonmail.com",
    "live.con": "live.com",
    "aol.con": "aol.com",
}

_TLD_TYPOS: dict[str, str] = {
    "con": "com",
    "cmo": "com",
    "ocm": "com",
    "comm": "com",
    "cpm": "com",
    "vom": "com",
    "xom": "com",
    "ogr": "org",
}

_KNOWN_PROVIDER_DOMAINS: frozenset[str] = frozenset(
    {
        "gmail.com",
        "yahoo.com",
        "outlook.com",
        "hotmail.com",
        "icloud.com",
        "proton.me",
        "protonmail.com",
        "live.com",
        "ymail.com",
        "aol.com",
        "zoho.com",
        "msn.com",
    }
)

_SAFE_NON_TYPO_DOMAINS: frozenset[str] = _KNOWN_PROVIDER_DOMAINS | frozenset(
    {
        "mail.com",
        "pm.me",
        "gmx.com",
        "me.com",
        "mac.com",
        "qq.com",
        "163.com",
        "126.com",
        "yahoo.co.in",
        "yahoo.co.uk",
        "yahoo.in",
        "rediffmail.com",
        "fastmail.com",
        "hey.com",
    }
)

_FUZZY_PROVIDER_TARGETS: tuple[str, ...] = (
    "gmail.com",
    "yahoo.com",
    "outlook.com",
    "hotmail.com",
    "icloud.com",
    "protonmail.com",
)

_DISPOSABLE_OR_RESERVED_DOMAINS: frozenset[str] = frozenset(
    {
        "example.com",
        "example.org",
        "example.net",
        "test.com",
        "localhost",
        "invalid",
        "mailinator.com",
        "guerrillamail.com",
        "guerrillamail.info",
        "sharklasers.com",
        "tempmail.com",
        "temp-mail.org",
        "10minutemail.com",
        "10minutemail.net",
        "yopmail.com",
        "yopmail.fr",
        "trashmail.com",
        "throwawaymail.com",
        "dispostable.com",
        "maildrop.cc",
        "getnada.com",
        "fakeinbox.com",
    }
)


class EmailValidationError(Exception):
    """Raised when an email fails format, domain, typo, or MX validation."""

    def __init__(self, detail: str, suggested_email: str | None = None) -> None:
        super().__init__(detail)
        self.detail = detail
        self.suggested_email = suggested_email


class EmailDeliveryError(Exception):
    """Raised when an email fails to send via Brevo SMTP."""

    def __init__(self, detail: str, status_code: int = 503) -> None:
        super().__init__(detail)
        self.detail = detail
        self.status_code = status_code


def normalize_email(raw_email: str) -> str:
    return raw_email.strip().lower()


def _is_edit_distance_one(a: str, b: str) -> bool:
    if abs(len(a) - len(b)) > 1 or a == b:
        return False
    if len(a) == len(b):
        diffs = 0
        i = 0
        while i < len(a):
            if a[i] != b[i]:
                if (
                    diffs == 0
                    and i + 1 < len(a)
                    and a[i] == b[i + 1]
                    and a[i + 1] == b[i]
                ):
                    i += 2
                    diffs += 1
                    continue
                diffs += 1
                if diffs > 1:
                    return False
            i += 1
        return diffs == 1

    shorter, longer = (a, b) if len(a) < len(b) else (b, a)
    i = j = 0
    skipped = False
    while i < len(shorter) and j < len(longer):
        if shorter[i] == longer[j]:
            i += 1
            j += 1
        else:
            if skipped:
                return False
            skipped = True
            j += 1
    return True


def detect_email_typo(normalized_email: str) -> str | None:
    """Return suggested full email if a well-known domain typo is detected."""
    if "@" not in normalized_email:
        return None
    local, domain = normalized_email.rsplit("@", 1)

    if domain in COMMON_DOMAIN_TYPOS:
        return f"{local}@{COMMON_DOMAIN_TYPOS[domain]}"

    if "." in domain:
        base, tld = domain.rsplit(".", 1)
        fixed_tld = _TLD_TYPOS.get(tld)
        if fixed_tld:
            candidate = f"{base}.{fixed_tld}"
            if candidate in _KNOWN_PROVIDER_DOMAINS:
                return f"{local}@{candidate}"

    if domain not in _SAFE_NON_TYPO_DOMAINS:
        for target in _FUZZY_PROVIDER_TARGETS:
            if _is_edit_distance_one(domain, target):
                return f"{local}@{target}"
    return None


def _check_domain_mx_records(domain: str) -> None:
    """Verify domain has valid DNS MX records (proof of domain routing only, not mailbox existence)."""
    resolver = dns.resolver.Resolver(configure=True)
    resolver.timeout = 3.0
    resolver.lifetime = 3.0

    try:
        answers = resolver.resolve(domain, "MX")
    except dns.resolver.NXDOMAIN as exc:
        raise EmailValidationError(
            f"The email domain '{domain}' does not exist."
        ) from exc
    except (dns.resolver.NoAnswer, dns.resolver.NoNameservers) as exc:
        raise EmailValidationError(
            f"The email domain '{domain}' has no mail exchange (MX) records configured."
        ) from exc
    except dns.exception.Timeout as exc:
        logger.warning("DNS MX lookup timed out for domain %s", domain)
        raise EmailDeliveryError(
            "Unable to verify email domain DNS records right now. Please try again.",
            status_code=503,
        ) from exc
    except dns.exception.DNSException as exc:
        logger.warning("DNS MX lookup error for domain %s: %s", domain, type(exc).__name__)
        raise EmailValidationError(
            f"The email domain '{domain}' cannot receive emails."
        ) from exc

    mx_hosts = [str(rdata.exchange).rstrip(".").lower() for rdata in answers]
    # RFC 7505 Null MX (".") explicitly rejects all inbound email
    valid_hosts = [
        h
        for h in mx_hosts
        if h
        and "." in h
        and h not in {"localhost", "0.0.0.0", "127.0.0.1"}
        and not h.endswith((".invalid", ".local", ".localhost", ".test"))
    ]
    if not valid_hosts:
        raise EmailValidationError(
            f"The email domain '{domain}' does not accept email."
        )


def _verify_mailbox_via_api(normalized_email: str) -> bool:
    """Verify deliverability via configured HTTPS API when EMAIL_VERIFICATION_API_KEY is set."""
    api_key = os.getenv("EMAIL_VERIFICATION_API_KEY", "").strip()
    if not api_key:
        return False

    provider = (
        os.getenv("EMAIL_VERIFICATION_PROVIDER", "abstract")
        .strip()
        .lower()
    )
    strict = (
        os.getenv("EMAIL_VERIFICATION_STRICT", "false").strip().lower()
        == "true"
    )
    encoded_email = urllib.parse.quote(normalized_email, safe="")
    encoded_key = urllib.parse.quote(api_key, safe="")

    urls = {
        "abstract": f"https://emailvalidation.abstractapi.com/v1/?api_key={encoded_key}&email={encoded_email}",
        "zerobounce": f"https://api.zerobounce.net/v2/validate?api_key={encoded_key}&email={encoded_email}",
        "emailable": f"https://api.emailable.com/v1/verify?api_key={encoded_key}&email={encoded_email}",
        "kickbox": f"https://api.kickbox.com/v2/verify?apikey={encoded_key}&email={encoded_email}",
    }
    url = urls.get(provider)
    if url is None:
        logger.warning("Unknown EMAIL_VERIFICATION_PROVIDER=%s", provider)
        return False

    req = urllib.request.Request(
        url,
        headers={"Accept": "application/json", "User-Agent": "Veyra/1.0"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            body = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError):
        logger.warning("Email verification API error provider=%s", provider)
        if strict:
            raise EmailDeliveryError(
                "Email verification service is temporarily unavailable. Please try again.",
                status_code=503,
            )
        return False

    if not isinstance(body, dict):
        return False

    if provider == "abstract":
        deliv = str(body.get("deliverability") or "").upper()
        is_disp = bool((body.get("is_disposable_email") or {}).get("value"))
        is_valid_fmt = (body.get("is_valid_format") or {}).get("value")
        is_mx = (body.get("is_mx_found") or {}).get("value")
        is_smtp = (body.get("is_smtp_valid") or {}).get("value")
        if (
            deliv == "UNDELIVERABLE"
            or is_disp
            or is_valid_fmt is False
            or is_mx is False
            or is_smtp is False
        ):
            raise EmailValidationError(
                "This email address appears undeliverable or does not exist."
            )
        return deliv == "DELIVERABLE"

    if provider == "zerobounce":
        zb_status = str(body.get("status") or "").lower()
        if zb_status in {"invalid", "spamtrap", "abuse", "do_not_mail"}:
            raise EmailValidationError(
                "This email address is undeliverable or cannot receive mail."
            )
        return zb_status == "valid"

    if provider == "emailable":
        state = str(body.get("state") or "").lower()
        if state in {"undeliverable", "disposable"}:
            raise EmailValidationError(
                "This email address appears undeliverable or disposable."
            )
        return state == "deliverable"

    if provider == "kickbox":
        result = str(body.get("result") or "").lower()
        if result == "undeliverable" or body.get("disposable") is True:
            raise EmailValidationError(
                "This email address appears undeliverable or disposable."
            )
        return result == "deliverable"

    return False


def validate_email_deliverability(
    raw_email: str, *, check_mx: bool = True, check_api: bool = True
) -> tuple[str, bool]:
    """Validate email syntax, domain typos, disposable list, MX records, and optional API verifier."""
    normalized = validate_email_address(raw_email, check_mx=check_mx)
    mailbox_verified = _verify_mailbox_via_api(normalized) if check_api else False
    return normalized, mailbox_verified


def validate_email_address(raw_email: str, *, check_mx: bool = True) -> str:
    """Normalize and strictly validate email format, typos, disposable domains, and MX records."""
    normalized = normalize_email(raw_email)
    if not normalized or "@" not in normalized or normalized.count("@") != 1:
        raise EmailValidationError("Enter a valid email address.")

    if len(normalized) > 254 or any(ch.isspace() for ch in normalized):
        raise EmailValidationError("Enter a valid email address.")

    local, domain = normalized.split("@", 1)
    if (
        not local
        or len(local) > 64
        or local.startswith(".")
        or local.endswith(".")
        or ".." in local
        or not _STRICT_LOCAL_RE.match(local)
    ):
        raise EmailValidationError("Enter a valid email address.")

    labels = domain.split(".")
    if (
        len(domain) > 253
        or len(labels) < 2
        or any(not _STRICT_LABEL_RE.match(label) for label in labels)
        or not _STRICT_TLD_RE.match(labels[-1])
    ):
        raise EmailValidationError("Enter a valid email domain.")

    try:
        ev = _ev_validate_email(normalized, check_deliverability=False)
        normalized = ev.normalized.lower()
        local, domain = normalized.split("@", 1)
    except EmailNotValidError as exc:
        raise EmailValidationError("Enter a valid email address.") from exc

    if domain in _DISPOSABLE_OR_RESERVED_DOMAINS or domain.endswith(
        (".invalid", ".local", ".localhost", ".test")
    ):
        raise EmailValidationError(
            "Disposable or reserved email domains are not allowed."
        )

    suggestion = detect_email_typo(normalized)
    if suggestion is not None:
        raise EmailValidationError(
            f"Invalid email domain '{domain}'. Did you mean '{suggestion}'?",
            suggested_email=suggestion,
        )

    if check_mx:
        _check_domain_mx_records(domain)

    return normalized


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

    try:
        ev_from = _ev_validate_email(from_email, check_deliverability=False)
        from_email = ev_from.normalized
    except EmailNotValidError as exc:
        raise EmailDeliveryError("Invalid SMTP_FROM_EMAIL configuration.") from exc

    if "\r" in from_name or "\n" in from_name:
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
    """Submit a 6-digit OTP email to Brevo SMTP with STARTTLS and inspect relay response."""
    cfg = _get_smtp_config()
    normalized_to = normalize_email(to_email)

    if purpose == "registration":
        subject = "Veyra – Verify Your Email Address"
        title = "Verify Your Email"
        tag = "registration-otp"
        intro = (
            "Welcome to Veyra! Enter the 6-digit verification code below to "
            "verify your email address and activate your account."
        )
    else:
        subject = "Veyra – Password Reset Code"
        title = "Reset Your Password"
        tag = "password-reset-otp"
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
    msg["To"] = normalized_to
    msg["X-Mailin-Tag"] = tag
    msg.set_content(plain_text)
    msg.add_alternative(_build_otp_html(title, intro, otp), subtype="html")

    try:
        with smtplib.SMTP(cfg["host"], cfg["port"], timeout=15) as server:
            server.ehlo()
            if cfg["use_tls"]:
                server.starttls(context=ssl.create_default_context())
                server.ehlo()
            server.login(cfg["login"], cfg["password"])
            refused = server.send_message(msg)
            if refused:
                logger.warning(
                    "Brevo SMTP refused recipient for tag=%s codes=%s",
                    tag,
                    {k: v[0] for k, v in refused.items()},
                )
                raise EmailDeliveryError(
                    "Recipient email address was rejected by the mail server.",
                    status_code=400,
                )
    except smtplib.SMTPRecipientsRefused as exc:
        logger.warning("Brevo SMTP recipients refused (%s)", tag)
        raise EmailDeliveryError(
            "Recipient email address was rejected by the mail server.",
            status_code=400,
        ) from exc
    except smtplib.SMTPSenderRefused as exc:
        logger.exception("Brevo SMTP sender refused (%s)", tag)
        raise EmailDeliveryError(
            "Email sender address was rejected by SMTP server.",
            status_code=503,
        ) from exc
    except smtplib.SMTPAuthenticationError as exc:
        logger.exception("Brevo SMTP authentication failed")
        raise EmailDeliveryError(
            "Email service authentication failed. Please try again later.",
            status_code=503,
        ) from exc
    except smtplib.SMTPResponseException as exc:
        logger.exception("Brevo SMTP error code=%s", exc.smtp_code)
        is_recipient_err = 500 <= exc.smtp_code < 600 and b"user" in (exc.smtp_error or b"").lower()
        raise EmailDeliveryError(
            (
                "Recipient email address appears invalid or rejected."
                if is_recipient_err
                else "Unable to accept verification email for delivery. Please try again later."
            ),
            status_code=400 if is_recipient_err else 503,
        ) from exc
    except (smtplib.SMTPException, OSError) as exc:
        logger.exception("Brevo SMTP email delivery failed")
        raise EmailDeliveryError(
            "Unable to connect to email delivery service. Please try again later.",
            status_code=503,
        ) from exc