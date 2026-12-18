import { createClient } from "npm:@supabase/supabase-js@2";

const OWNER_COPY_EMAIL = "wesker.hung@outlook.com";
const RESEND_BATCH_ENDPOINT = "https://api.resend.com/emails/batch";
const RESEND_FROM = "瑋瑋老師的撒野記事錄 <notification@mail.weiweipaigu.com>";
const REPLY_TO = "wesker.hung@outlook.com";
const MAX_BATCH_SIZE = 100;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json; charset=utf-8",
    },
  });
}

function escapeHtml(value: unknown): string {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#039;");
}

function nl2br(value: unknown): string {
  return escapeHtml(value).replace(/\r?\n/g, "<br>");
}

function formatDate(value: string | null): string {
  if (!value) return "—";
  const [y, m, d] = value.split("-");
  return `${y}/${m}/${d}`;
}

function formatTime(value: string | null): string {
  return value ? value.slice(0, 5) : "";
}

function statusesForGroup(group: string): string[] | null {
  if (group === "active") return ["confirmed", "pending"];
  if (group === "active_waitlist") return ["confirmed", "pending", "waitlisted"];
  if (group === "waitlist") return ["waitlisted"];
  return null;
}

function chunks<T>(items: T[], size: number): T[][] {
  const result: T[][] = [];
  for (let i = 0; i < items.length; i += size) {
    result.push(items.slice(i, i + size));
  }
  return result;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { status: 200, headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return json({ ok: false, error: "POST only" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const resendApiKey = Deno.env.get("RESEND_API_KEY");

  if (!supabaseUrl || !anonKey) {
    console.error("SERVER_ENV_ERROR", {
      hasSupabaseUrl: !!supabaseUrl,
      hasAnonKey: !!anonKey,
    });
    return json({ ok: false, error: "Supabase server environment missing" }, 500);
  }

  if (!resendApiKey) {
    console.error("RESEND_ENV_ERROR");
    return json({ ok: false, error: "RESEND_API_KEY missing" }, 500);
  }

  const authHeader = req.headers.get("Authorization") || "";
  const jwt = authHeader.replace(/^Bearer\s+/i, "");

  if (!jwt) {
    console.error("AUTH_ERROR", { reason: "Missing bearer token" });
    return json({ ok: false, error: "Unauthorized" }, 401);
  }

  // 先用一般 Auth client 驗證目前登入者的 JWT。
  // 不使用 accessToken option，避免 supabase-js 禁止呼叫 auth.getUser()。
  const authClient = createClient(supabaseUrl, anonKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const { data: userData, error: userError } = await authClient.auth.getUser(jwt);

  if (userError) {
    console.error("AUTH_USER_ERROR", {
      message: userError.message,
      status: userError.status,
    });
    return json({ ok: false, error: "Unable to verify admin session" }, 401);
  }

  if (!userData?.user?.id) return json({ ok: false, error: "Admin only" }, 403);

  // Data API 專用 client：把同一顆已驗證的 Admin JWT
  // 明確放進 Authorization header，讓既有 RLS 規則判斷身分。
  const userClient = createClient(supabaseUrl, anonKey, {
    global: {
      headers: {
        Authorization: `Bearer ${jwt}`,
      },
    },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const { data: allowed, error: accessError } = await userClient.rpc("site_media_is_admin");
  if (accessError || allowed !== true) return json({ ok: false, error: "Admin only" }, 403);

  let body: any;
  try {
    body = await req.json();
  } catch (error) {
    console.error("INVALID_JSON", {
      error: error instanceof Error ? error.message : String(error),
    });
    return json({ ok: false, error: "Invalid JSON" }, 400);
  }

  const eventId = Number(body?.event_id);
  const recipientGroup = String(body?.recipient_group || "");
  const subject = String(body?.subject || "").trim();
  const message = String(body?.message || "").trim();
  const statuses = statusesForGroup(recipientGroup);

  console.log("NOTIFICATION_REQUEST", {
    event_id: eventId,
    recipient_group: recipientGroup,
    statuses,
    subject_length: subject.length,
    message_length: message.length,
  });

  if (!Number.isInteger(eventId) || eventId <= 0) {
    return json({ ok: false, error: "Invalid event id", event_id: eventId }, 400);
  }

  if (!statuses) {
    return json({
      ok: false,
      error: "Invalid recipient group",
      recipient_group: recipientGroup,
    }, 400);
  }

  if (!subject || subject.length > 200) {
    return json({
      ok: false,
      error: "Subject is required and must be <= 200 characters",
    }, 400);
  }

  if (!message || message.length > 10000) {
    return json({
      ok: false,
      error: "Message is required and must be <= 10000 characters",
    }, 400);
  }

  const [
    { data: eventRows, error: eventError },
    { data: registrations, error: regError },
  ] = await Promise.all([
    userClient
      .from("events")
      .select("id,title,event_date,start_time,end_time,location")
      .eq("id", eventId)
      .limit(1),

    userClient
      .from("registrations")
      .select("id,name,email,status")
      .eq("event_id", eventId)
      .in("status", statuses),
  ]);

  if (eventError) {
    console.error("EVENT_QUERY_ERROR", {
      event_id: eventId,
      message: eventError.message,
      details: eventError.details,
      hint: eventError.hint,
      code: eventError.code,
    });

    return json({
      ok: false,
      error: "Event query failed",
      event_id: eventId,
      details: eventError.message,
      code: eventError.code,
    }, 500);
  }

  const event = eventRows?.[0] ?? null;

  if (!event) {
    console.error("EVENT_NOT_FOUND", {
      event_id: eventId,
      returned_rows: eventRows?.length ?? 0,
    });

    return json({
      ok: false,
      error: "Event not found",
      event_id: eventId,
    }, 404);
  }

  if (regError) {
    console.error("REGISTRATION_QUERY_ERROR", {
      event_id: eventId,
      statuses,
      message: regError.message,
      details: regError.details,
      hint: regError.hint,
      code: regError.code,
    });

    return json({
      ok: false,
      error: "Unable to load recipients",
      event_id: eventId,
      details: regError.message,
      code: regError.code,
    }, 500);
  }

  console.log("QUERY_RESULT", {
    event_id: eventId,
    event_title: event.title,
    registrations_found: registrations?.length ?? 0,
  });

  const recipientMap = new Map<string, { email: string; name: string }>();

  for (const registration of registrations || []) {
    const recipientEmail = String(registration.email || "").trim();

    if (!recipientEmail || !recipientEmail.includes("@")) {
      console.warn("SKIP_INVALID_EMAIL", {
        registration_id: registration.id,
        email: recipientEmail || null,
      });
      continue;
    }

    const key = recipientEmail.toLowerCase();

    if (!recipientMap.has(key)) {
      recipientMap.set(key, {
        email: recipientEmail,
        name: String(registration.name || "").trim(),
      });
    }
  }

  const recipients = [...recipientMap.values()];

  console.log("RECIPIENT_RESULT", {
    event_id: eventId,
    recipient_group: recipientGroup,
    recipient_count: recipients.length,
  });

  if (!recipients.length) {
    return json({
      ok: false,
      error: "No eligible recipient emails for this event/group",
      event_id: eventId,
      recipient_group: recipientGroup,
    }, 400);
  }

  const startTime = formatTime(event.start_time);
  const endTime = formatTime(event.end_time);
  const timeText = startTime && endTime
    ? `${startTime}–${endTime}`
    : startTime || endTime || "—";

  const makeEmail = (recipient: { email: string; name: string }) => {
    const greeting = recipient.name ? `${recipient.name} 您好：` : "您好：";

    const html = `<!doctype html>
<html lang="zh-Hant">
<body style="margin:0;background:#f7f5ef;font-family:Arial,'Noto Sans TC',sans-serif;color:#2f3a33;line-height:1.7;">
  <div style="max-width:680px;margin:0 auto;padding:28px 16px;">
    <div style="background:#ffffff;border:1px solid #dfe6df;border-radius:20px;overflow:hidden;">
      <div style="padding:24px 28px;background:#e8efe8;">
        <div style="font-size:22px;font-weight:700;">瑋瑋老師的撒野記事錄</div>
        <div style="margin-top:5px;color:#66756b;">本場活動通知</div>
      </div>

      <div style="padding:26px 28px;">
        <p style="margin-top:0;">${escapeHtml(greeting)}</p>

        <div style="margin:18px 0 24px;">
          ${nl2br(message)}
        </div>

        <div style="background:#fbfbf8;border:1px solid #dfe6df;border-radius:14px;padding:16px;">
          <div><strong>活動：</strong>${escapeHtml(event.title)}</div>
          <div><strong>日期：</strong>${escapeHtml(formatDate(event.event_date))}</div>
          <div><strong>時間：</strong>${escapeHtml(timeText)}</div>
          <div><strong>地點：</strong>${escapeHtml(event.location || "—")}</div>
        </div>

        <div style="margin-top:28px;padding-top:18px;border-top:1px solid #dfe6df;color:#66756b;">
          瑋瑋老師的撒野記事錄<br>
          若需回覆本信，請直接使用 Reply。
        </div>
      </div>
    </div>
  </div>
</body>
</html>`;

    const text = [
      greeting,
      "",
      message,
      "",
      `活動：${event.title}`,
      `日期：${formatDate(event.event_date)}`,
      `時間：${timeText}`,
      `地點：${event.location || "—"}`,
      "",
      "瑋瑋老師的撒野記事錄",
    ].join("\n");

    return {
      from: RESEND_FROM,
      to: [recipient.email],
      reply_to: REPLY_TO,
      subject,
      html,
      text,
    };
  };

  const emailPayloads = recipients.map(makeEmail);
  const batchGroups = chunks(emailPayloads, MAX_BATCH_SIZE);

  let sentCount = 0;
  let failedCount = 0;

  const failedBatches: Array<{
    batch: number;
    count: number;
    error: string;
  }> = [];

  for (let i = 0; i < batchGroups.length; i++) {
    const batch = batchGroups[i];

    console.log("RESEND_BATCH_START", {
      event_id: eventId,
      batch: i + 1,
      batch_size: batch.length,
    });

    try {
      const response = await fetch(RESEND_BATCH_ENDPOINT, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${resendApiKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(batch),
      });

      const raw = await response.text();

      let data: any = null;
      try {
        data = raw ? JSON.parse(raw) : null;
      } catch {
        data = null;
      }

      if (!response.ok) {
        console.error("RESEND_BATCH_ERROR", {
          event_id: eventId,
          batch: i + 1,
          status: response.status,
          response: data ?? raw,
        });

        throw new Error(
          `Resend batch failed (${response.status}): ${
            typeof data === "object" ? JSON.stringify(data) : raw
          }`,
        );
      }

      const ids = Array.isArray(data?.data) ? data.data : [];
      sentCount += ids.length;

      if (ids.length < batch.length) {
        const missing = batch.length - ids.length;
        failedCount += missing;

        failedBatches.push({
          batch: i + 1,
          count: missing,
          error: "Provider returned fewer message IDs than submitted",
        });

        console.error("RESEND_BATCH_PARTIAL", {
          event_id: eventId,
          batch: i + 1,
          submitted: batch.length,
          accepted: ids.length,
        });
      } else {
        console.log("RESEND_BATCH_SUCCESS", {
          event_id: eventId,
          batch: i + 1,
          sent: ids.length,
        });
      }
    } catch (error) {
      const errorText = error instanceof Error ? error.message : String(error);

      failedCount += batch.length;

      failedBatches.push({
        batch: i + 1,
        count: batch.length,
        error: errorText.slice(0, 1000),
      });

      console.error("RESEND_BATCH_EXCEPTION", {
        event_id: eventId,
        batch: i + 1,
        count: batch.length,
        error: errorText,
      });
    }
  }

  // 額外寄一封「本次活動通知副本」給管理員本人。
  // 注意：這裡是獨立寄送一次，不把管理員放進每位參加者的 BCC，
  // 否則有 10 位收件者時，管理員會收到 10 份副本。
  let ownerCopySent = false;
  let ownerCopyError: string | null = null;

  try {
    const ownerCopyHtml = `<!doctype html>
<html lang="zh-Hant">
<body style="margin:0;background:#f7f5ef;font-family:Arial,'Noto Sans TC',sans-serif;color:#2f3a33;line-height:1.7;">
  <div style="max-width:680px;margin:0 auto;padding:28px 16px;">
    <div style="background:#ffffff;border:1px solid #dfe6df;border-radius:20px;overflow:hidden;">
      <div style="padding:24px 28px;background:#e8efe8;">
        <div style="font-size:22px;font-weight:700;">瑋瑋老師的撒野記事錄</div>
        <div style="margin-top:5px;color:#66756b;">活動通知寄送副本</div>
      </div>

      <div style="padding:26px 28px;">
        <p style="margin-top:0;">
          此信為本次活動通知的管理員副本。
        </p>

        <div style="margin:18px 0 24px;">
          ${nl2br(message)}
        </div>

        <div style="background:#fbfbf8;border:1px solid #dfe6df;border-radius:14px;padding:16px;">
          <div><strong>活動：</strong>${escapeHtml(event.title)}</div>
          <div><strong>日期：</strong>${escapeHtml(formatDate(event.event_date))}</div>
          <div><strong>時間：</strong>${escapeHtml(timeText)}</div>
          <div><strong>地點：</strong>${escapeHtml(event.location || "—")}</div>
          <div><strong>實際收件人數：</strong>${recipients.length}</div>
        </div>

        <div style="margin-top:20px;color:#66756b;">
          這是一封管理員副本，不代表參加者彼此可看到其他人的 Email。
        </div>
      </div>
    </div>
  </div>
</body>
</html>`;

    const ownerCopyText = [
      "此信為本次活動通知的管理員副本。",
      "",
      message,
      "",
      `活動：${event.title}`,
      `日期：${formatDate(event.event_date)}`,
      `時間：${timeText}`,
      `地點：${event.location || "—"}`,
      `實際收件人數：${recipients.length}`,
    ].join("\n");

    const ownerResponse = await fetch(RESEND_BATCH_ENDPOINT, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${resendApiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify([
        {
          from: RESEND_FROM,
          to: [OWNER_COPY_EMAIL],
          reply_to: REPLY_TO,
          subject: `[活動通知副本] ${subject}`,
          html: ownerCopyHtml,
          text: ownerCopyText,
        },
      ]),
    });

    const ownerRaw = await ownerResponse.text();

    if (!ownerResponse.ok) {
      ownerCopyError = `Owner copy failed (${ownerResponse.status}): ${ownerRaw}`.slice(0, 1000);
      console.error("OWNER_COPY_ERROR", {
        event_id: eventId,
        status: ownerResponse.status,
        response: ownerRaw,
      });
    } else {
      ownerCopySent = true;
      console.log("OWNER_COPY_SUCCESS", {
        event_id: eventId,
        email: OWNER_COPY_EMAIL,
      });
    }
  } catch (error) {
    ownerCopyError =
      error instanceof Error ? error.message : String(error);

    console.error("OWNER_COPY_EXCEPTION", {
      event_id: eventId,
      error: ownerCopyError,
    });
  }

  console.log("NOTIFICATION_COMPLETE", {
    event_id: eventId,
    recipient_count: recipients.length,
    sent_count: sentCount,
    failed_count: failedCount,
    owner_copy_sent: ownerCopySent,
  });

  return json({
    ok: failedCount === 0,
    event_id: eventId,
    recipient_group: recipientGroup,
    recipient_count: recipients.length,
    sent_count: sentCount,
    failed_count: failedCount,
    failed_batches: failedBatches,
    owner_copy_sent: ownerCopySent,
    owner_copy_error: ownerCopyError,
  }, failedCount === 0 ? 200 : 207);
});