# Phase 1 — Supabase OTP & Anti-Bot Setup Checklist

The mobile app (`auth_dialog.dart`, `auth_otp_flow.dart`, `otp_verification_step.dart`) is already wired for 6-digit email OTP verification on signup and password reset. Complete these settings in your **Supabase Dashboard** to turn it on.

---

## 1. Custom SMTP (Required for reliable OTP delivery)
Supabase's built-in sender is capped at only a few emails/hour across the whole project.

Go to **Authentication → SMTP Settings** and enable **Custom SMTP**.
Recommended free tier: **Resend** or **Brevo**.
- **Host:** e.g. `smtp.resend.com` (Resend) or `smtp-relay.brevo.com` (Brevo)
- **Port:** `465` (SSL) or `587` (TLS)
- **Username:** `resend` (for Resend) or your Brevo SMTP login
- **Password:** your SMTP API key
- **Sender email / name:** `no-reply@yourdomain.com` / `Paatu Padava`

---

## 2. Switch Email Templates to 6-Digit OTP
Go to **Authentication → Email Templates**:

### Confirm signup
- **Subject:** `Your Paatu Padava verification code`
- **Body:**
```html
<h2>Verify your email</h2>
<p>Enter this 6-digit code in Paatu Padava to verify your account:</p>
<p style="font-size: 28px; font-weight: bold; letter-spacing: 6px;">{{ .Token }}</p>
<p>This code expires in 10 minutes. If you didn't request this, you can ignore this email.</p>
```

### Reset password
- **Subject:** `Reset your Paatu Padava password`
- **Body:**
```html
<h2>Reset your password</h2>
<p>Enter this 6-digit code in Paatu Padava to choose a new password:</p>
<p style="font-size: 28px; font-weight: bold; letter-spacing: 6px;">{{ .Token }}</p>
<p>This code expires in 10 minutes. If you didn't request this, you can ignore this email.</p>
```

---

## 3. Email Provider & OTP Expiry
Go to **Authentication → Sign In / Providers → Email**:
- **Enable Email provider:** ON
- **Confirm email:** ON (prevents unverified accounts from getting a session JWT)
- **Email OTP Expiration:** `600` seconds (10 minutes)
- **Email OTP Length:** `6` digits

---

## 4. Rate Limits & Bot Protection
Go to **Authentication → Rate Limits**:
- Keep sign-ups / OTP emails tight per IP (e.g., 5–10 emails/hour for small launch).

Go to **Authentication → Attack Protection**:
- Enable **CAPTCHA protection** → select **Cloudflare Turnstile** (free tier).
- Paste your **Turnstile Secret Key** from Cloudflare Dashboard.
- Save your **Turnstile Site Key** and share it to wire Phase 3 (`captchaToken`) in the app.

---

## 5. Block Disposable Email Domains (SQL Auth Hook)
1. Run [20261227_block_disposable_emails.sql](migrations/20261227_block_disposable_emails.sql) in **Supabase → SQL Editor**.
2. Go to **Authentication → Hooks → Before User Created**.
3. Select **Postgres Function** → `public.hook_block_disposable_email` → **Enable**.
4. To block more domains later, insert rows into `public.blocked_email_domains`.
