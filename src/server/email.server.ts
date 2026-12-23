import { escapeHtml } from "@/lib/shared/sanitize";
import { db } from "./db.server";
import { env } from "./env.server";
import { log } from "./logger.server";

export type EmailResult = { status: "sent" | "failed" | "skipped"; id?: string };

/**
 * Transactional email via Resend. Every attempt (including "skipped" when no API key is
 * configured) is recorded in notification_delivery_events.
 */
export async function sendEmail(opts: {
  to: string;
  subject: string;
  html: string;
  text?: string;
  replyTo?: string;
  template: string;
  relatedType?: string;
  relatedId?: string | null;
}): Promise<EmailResult> {
  const key = env.resendApiKey();
  let result: EmailResult = { status: "skipped" };
  let error: string | undefined;
  if (key) {
    try {
      const res = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          from: env.mailFrom(),
          to: [opts.to],
          subject: opts.subject,
          html: opts.html,
          ...(opts.text ? { text: opts.text } : {}),
          ...(opts.replyTo ? { reply_to: opts.replyTo } : {}),
        }),
      });
      const json = (await res.json().catch(() => ({}))) as { id?: string; message?: string };
      if (res.ok) result = { status: "sent", id: json.id };
      else {
        result = { status: "failed" };
        error = `${res.status} ${json.message ?? ""}`.slice(0, 300);
      }
    } catch (e) {
      result = { status: "failed" };
      error = e instanceof Error ? e.message.slice(0, 300) : "send failed";
    }
  }
  if (result.status !== "sent")
    log(result.status === "failed" ? "error" : "warn", "email not sent", {
      template: opts.template,
      status: result.status,
      error,
    });
  const ins = await db()
    .from("notification_delivery_events")
    .insert({
      channel: "email",
      template: opts.template,
      recipient: opts.to.toLowerCase(),
      subject: opts.subject.slice(0, 200),
      status: result.status,
      provider_message_id: result.id ?? null,
      error: error ?? (result.status === "skipped" ? "RESEND_API_KEY not configured" : null),
      related_type: opts.relatedType ?? null,
      related_id: opts.relatedId ?? null,
    });
  if (ins.error) log("error", "delivery log write failed", { error: ins.error.message });
  return result;
}

const BRAND = {
  navy: "#072A6C",
  green: "#0DAA77",
  name: "AM Consulting &amp; Hauling",
  address: "5300 Memorial Dr. Unit 103C, Stone Mountain, GA 30083",
  email: "info@amconsultingllc.net",
  phone: "(404) 555-0100",
};

export function siteUrl(request?: Request): string {
  const configured = env.publicSiteUrl();
  if (configured) return configured.replace(/\/$/, "");
  try {
    return request ? new URL(request.url).origin : "https://amconsultingllc.net";
  } catch {
    return "https://amconsultingllc.net";
  }
}

/** Shared branded email layout. All dynamic values must be escaped by the caller via `e()`. */
export function emailLayout(
  title: string,
  bodyHtml: string,
  opts: { footerNote?: string; logoUrl?: string } = {},
): string {
  const logoBlock = opts.logoUrl
    ? `<img src="${e(opts.logoUrl)}" alt="${BRAND.name}" width="180" style="display:block;height:auto;max-width:180px" />`
    : `<span style="color:#fff;font-weight:700;font-size:18px;letter-spacing:-0.3px">${BRAND.name}</span>`;
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title></head>
<body style="margin:0;padding:0;background:#F4F7FB">
<table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="background:#F4F7FB">
<tr><td align="center" style="padding:24px 16px">
<table role="presentation" cellpadding="0" cellspacing="0" width="600" style="max-width:600px;width:100%;background:#ffffff;border-radius:8px;overflow:hidden;font-family:Inter,Arial,sans-serif;color:#1F2937">
  <tr><td style="background:${BRAND.navy};padding:20px 28px">${logoBlock}</td></tr>
  <tr><td style="padding:32px 28px">
    <h1 style="color:${BRAND.navy};font-size:22px;font-weight:700;margin:0 0 20px;line-height:1.3">${title}</h1>
    ${bodyHtml}
  </td></tr>
  <tr><td style="padding:20px 28px;border-top:1px solid #E5E7EB;background:#F9FAFB;font-size:12px;color:#6B7280">
    ${opts.footerNote ? `<p style="margin:0 0 10px">${opts.footerNote}</p>` : ""}
    <p style="margin:0 0 4px"><strong style="color:#374151">${BRAND.name}</strong></p>
    <p style="margin:0 0 4px">${BRAND.address}</p>
    <p style="margin:0"><a href="mailto:${BRAND.email}" style="color:${BRAND.navy};text-decoration:none">${BRAND.email}</a></p>
  </td></tr>
</table>
</td></tr>
</table>
</body></html>`;
}

/**
 * Professional invitation email with AM Consulting LLC branding.
 * Sent when an admin invites a staff member.
 */
export function invitationEmail(opts: {
  recipientName: string | null;
  roles: string[];
  activationLink: string;
  siteOrigin: string;
}): { html: string; text: string } {
  const greeting = opts.recipientName ? `Hi ${e(opts.recipientName)},` : "Hi,";
  const roleList = opts.roles.length
    ? opts.roles.join(", ")
    : "Staff";
  const logoUrl = `${opts.siteOrigin}/media/am-consulting-logo-transparent.png`;

  const html = emailLayout(
    "You've been invited to AMCMS",
    `<p style="color:#374151;margin:0 0 16px;font-size:15px">${greeting}</p>
     <p style="color:#374151;margin:0 0 16px;font-size:15px">You have been invited to access the <strong>AM Consulting &amp; Hauling</strong> management system (AMCMS) with the following role:</p>
     <table role="presentation" cellpadding="0" cellspacing="0" style="margin:0 0 20px">
       <tr><td style="background:#F0F4FF;border-left:3px solid ${BRAND.navy};padding:10px 16px;border-radius:0 4px 4px 0;font-size:14px;color:${BRAND.navy};font-weight:600">${e(roleList)}</td></tr>
     </table>
     <p style="color:#374151;margin:0 0 24px;font-size:15px">Click the button below to verify your email address, create your password, and set up two-factor authentication. <strong>This link expires in 24 hours.</strong></p>
     ${emailButton("Verify Email &amp; Create Account", opts.activationLink)}
     <table role="presentation" cellpadding="0" cellspacing="0" style="margin:24px 0 0;width:100%">
       <tr><td style="background:#FFFBEB;border:1px solid #FDE68A;border-radius:6px;padding:12px 16px;font-size:13px;color:#92400E">
         <strong>Security notice:</strong> If you did not expect this invitation, please disregard this email and do not click the link. Contact <a href="mailto:${BRAND.email}" style="color:#92400E">${BRAND.email}</a> if you believe this was sent in error.
       </td></tr>
     </table>`,
    {
      footerNote: "This is a one-time invitation link. It cannot be used more than once and expires in 24 hours.",
      logoUrl,
    },
  );

  const text = [
    `You've been invited to AMCMS — AM Consulting & Hauling`,
    "",
    greeting.replace(/<[^>]+>/g, ""),
    "",
    `You have been invited to access the AM Consulting & Hauling management system (AMCMS) with the role: ${roleList}`,
    "",
    `Activate your account here (expires in 24 hours):`,
    opts.activationLink,
    "",
    `Security notice: If you did not expect this invitation, disregard this email.`,
    `Contact ${BRAND.email} if you believe this was sent in error.`,
    "",
    `${BRAND.name} · ${BRAND.address}`,
  ].join("\n");

  return { html, text };
}

export const e = escapeHtml;

export function emailTable(rows: [string, string | number | null | undefined][]): string {
  return `<table style="width:100%;border-collapse:collapse;font-size:14px">${rows
    .map(
      ([k, v]) =>
        `<tr><td style="padding:6px 0;color:#6B7280;width:170px;vertical-align:top">${e(k)}</td><td style="padding:6px 0"><strong>${e(String(v ?? "—") || "—")}</strong></td></tr>`,
    )
    .join("")}</table>`;
}

export function emailButton(label: string, href: string): string {
  return `<p style="margin:24px 0"><a href="${e(href)}" style="display:inline-block;background:${BRAND.green};color:#041A3D;font-weight:700;text-decoration:none;padding:12px 20px;border-radius:8px">${e(label)}</a></p>`;
}
