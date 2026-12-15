import logging
import os
import httpx

logger = logging.getLogger(__name__)


def _mask_email(email: str) -> str:
    local, sep, domain = email.partition("@")
    if not sep or not local:
        return "***"
    return f"{local[0]}***@{domain}"


def send_password_reset_email(to_email: str, otp: str) -> bool:
    """
    Sends a password reset email via a Google Apps Script Webhook.
    Bypasses SMTP port blocking on Hugging Face using HTTP POST.
    """
    webhook_url = os.getenv("GOOGLE_SCRIPT_URL")

    if not webhook_url:
        logger.error("GOOGLE_SCRIPT_URL environment variable is not set.")
        return False

    try:
        # Step 2: Make the POST request to the webhook
        # The payload matches the Google Apps Script EXPECTATIONS (to, otp)
        response = httpx.post(
            webhook_url, 
            json={"to": to_email, "otp": otp}, 
            timeout=10.0
        )
        
        # Step 3: Parse response and check for success
        if response.status_code == 200:
            result = response.json()
            if result.get("status") == "success":
                logger.info("Password reset email sent via Webhook to %s", _mask_email(to_email))
                return True
            else:
                logger.warning("Webhook email error: %s", result.get("message", "Unknown error"))
        else:
            logger.warning("Webhook email server error: status=%s", response.status_code)
            
        return False
        
    except Exception as e:
        logger.error("Exception while sending email via Webhook: %s", e)
        return False
