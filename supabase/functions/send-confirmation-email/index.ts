import { createClient } from "npm:@supabase/supabase-js@2";

const RESEND_ENDPOINT = "https://api.resend.com/emails";
const RESEND_FROM = "瑋瑋老師的撒野記事錄 <notification@mail.weiweipaigu.com>";
const REPLY_TO = "wesker.hung@outlook.com";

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

function formatDateTime(value: string | null): string {
  if (!value) return "—";

  return new Intl.DateTimeFormat("zh-TW", {
    timeZone: "Asia/Taipei",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(new Date(value));
}

function statusText(status: string): string {
  if (status === "confirmed") return "已確認";
  if (status === "pending") return "待付款";
  if (status === "waitlisted") return "備取";
  if (status === "cancelled") return "已取消";
  return status;
}


async function secureEqual(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [aHash, bHash] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);

  const aBytes = new Uint8Array(aHash);
  const bBytes = new Uint8Array(bHash);

  if (aBytes.length !== bBytes.length) return false;

  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff === 0;
}

Deno.serve(async (req) => {
  // Browser calls from admin.weiweipaigu.com require a CORS preflight.
  if (req.method === "OPTIONS") {
    return new Response("ok", {
      status: 200,
      headers: corsHeaders,
    });
  }

  if (req.method !== "POST") {
    return json({ ok: false, error: "POST only" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!serviceRole) {
    return json({ ok: false, error: "SUPABASE_SERVICE_ROLE_KEY missing" }, 500);
  }

  const admin = createClient(supabaseUrl, serviceRole, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  let body: any;

  try {
    body = await req.json();
  } catch {
    return json({ ok: false, error: "Invalid JSON" }, 400);
  }

  const looksLikeWebhook =
    body?.type === "INSERT" &&
    body?.table === "registrations" &&
    body?.schema === "public" &&
    Number(body?.record?.id) > 0;

  let isWebhook = false;
  let isManual = false;

  if (looksLikeWebhook) {
    const expectedSecret = Deno.env.get("WEBHOOK_SECRET") || "";
    const suppliedSecret = req.headers.get("X-Webhook-Secret") || "";

    if (
      !expectedSecret ||
      !suppliedSecret ||
      !(await secureEqual(expectedSecret, suppliedSecret))
    ) {
      return json({ ok: false, error: "Invalid webhook signature" }, 403);
    }

    isWebhook = true;
  } else {
    const authHeader = req.headers.get("Authorization") || "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");

    if (!jwt) {
      return json({ ok: false, error: "Unauthorized" }, 401);
    }

    const { data: userData, error: userError } = await admin.auth.getUser(jwt);
    if (userError || !userData?.user?.id) {
      return json({ ok: false, error: "Admin only" }, 403);
    }
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    if (!anonKey) return json({ ok: false, error: "Server configuration missing" }, 500);
    const accessClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: `Bearer ${jwt}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: allowed, error: accessError } = await accessClient.rpc("site_media_is_admin");
    if (accessError || allowed !== true) {
      return json({ ok: false, error: "Admin only" }, 403);
    }

    isManual = true;
  }

  const registrationId = isWebhook
    ? Number(body.record.id)
    : Number(body?.registration_id);

  if (!Number.isInteger(registrationId) || registrationId <= 0) {
    return json({ ok: false, error: "Invalid registration id" }, 400);
  }

  const { data: registration, error: regError } = await admin
    .from("registrations")
    .select(`
      id,event_id,name,phone,email,line_id,quantity,status,payment_status,payment_due_at,
      created_at,public_reference,note,
      participants(id,name,birthday)
    `)
    .eq("id", registrationId)
    .single();

  if (regError || !registration) {
    return json({ ok: false, error: "Registration not found" }, 404);
  }

  if (!["confirmed", "pending", "waitlisted"].includes(registration.status)) {
    await admin.from("email_logs").insert({
      registration_id: registrationId,
      email_type: "confirmation",
      recipient: registration.email,
      status: "skipped",
      error_message: `registration status = ${registration.status}`,
      is_manual: isManual,
    });

    return json({ ok: true, skipped: true, reason: "registration inactive" });
  }

  // 自動 webhook：防止重複寄送同一筆 INSERT 的第一封信。
  // Admin 手動重寄或備取轉正時不套用這個限制。
  if (!isManual) {
    const { data: sentBefore } = await admin
      .from("email_logs")
      .select("id")
      .eq("registration_id", registrationId)
      .eq("email_type", "confirmation")
      .eq("status", "sent")
      .limit(1);

    if (sentBefore?.length) {
      return json({ ok: true, skipped: true, reason: "already sent" });
    }
  }

  const [
    { data: event, error: eventError },
    { data: settings, error: settingsError },
  ] = await Promise.all([
    admin
      .from("events")
      .select("id,title,event_date,start_time,end_time,location,price")
      .eq("id", registration.event_id)
      .single(),

    admin
      .from("email_settings")
      .select("*")
      .eq("id", 1)
      .single(),
  ]);

  if (eventError || !event) {
    return json({ ok: false, error: "Event not found" }, 404);
  }

  if (settingsError || !settings) {
    return json({ ok: false, error: "Email settings not found" }, 500);
  }

  if (!settings.enabled && !isManual) {
    await admin.from("email_logs").insert({
      registration_id: registrationId,
      email_type: "confirmation",
      recipient: registration.email,
      status: "skipped",
      error_message: "automatic email disabled",
      is_manual: false,
    });

    return json({ ok: true, skipped: true, reason: "automatic email disabled" });
  }

  const participants = (registration.participants || [])
    .slice()
    .sort((a: any, b: any) => Number(a.id) - Number(b.id));

  const timeText = [
    formatTime(event.start_time),
    formatTime(event.end_time),
  ].filter(Boolean).join("–") || "—";

  const priceText = Number(event.price || 0) > 0
    ? `NT$ ${Number(event.price).toLocaleString("zh-TW")} 起・詳見活動說明`
    : "詳見活動說明";

  const publicReference = String(
    registration.public_reference || registration.id
  );

  let waitlistPosition: number | null = null;

  if (registration.status === "waitlisted") {
    const { count } = await admin
      .from("registrations")
      .select("id", { count: "exact", head: true })
      .eq("event_id", registration.event_id)
      .eq("status", "waitlisted")
      .lte("id", registration.id);

    waitlistPosition = count ?? null;
  }

  const isWaitlist = registration.status === "waitlisted";
  const isPending = registration.status === "pending";

  const subject = isWaitlist
    ? `【${settings.sender_name}】${event.title}－備取登記通知`
    : String(settings.subject_template || "")
        .replaceAll("{{event_title}}", event.title)
        .replaceAll("{{registration_id}}", publicReference)
        .replaceAll("{{public_reference}}", publicReference)
        .replaceAll("{{contact_name}}", registration.name);

  const statusNoticeHtml = isWaitlist
    ? `
      <div style="margin:18px 0;padding:16px;background:#fbf3dd;border:1px solid #ead9ad;border-radius:14px;">
        <div style="font-weight:700;font-size:17px;">
          目前狀態：備取${waitlistPosition ? `（第 ${waitlistPosition} 組）` : ""}
        </div>
        <div style="margin-top:7px;color:#6e5b36;">
          備取不占正式名額，請先不要匯款。若有名額釋出，
          將由瑋瑋老師人工判斷是否轉為正取，不會由系統自動遞補。
          若希望進一步確認，請與瑋瑋老師聯繫。
        </div>
      </div>`
    : isPending
      ? `
      <div style="margin:18px 0;padding:16px;background:#e8efe8;border:1px solid #cfe0d2;border-radius:14px;">
        <div style="font-weight:700;font-size:17px;">目前狀態：待付款・名額已暫時保留</div>
        <div style="margin-top:7px;">
          付款提醒期限：<strong>${escapeHtml(formatDateTime(registration.payment_due_at))}</strong><br>
          原則上請於報名後 5 日內完成付款。管理員確認收到款項後，
          報名狀態會更新為「已確認」。逾期未付款者，主辦方得視活動名額與實際聯繫情形
          手動取消報名並釋出名額。
        </div>
      </div>`
      : `
      <div style="margin:18px 0;padding:16px;background:#e8efe8;border:1px solid #cfe0d2;border-radius:14px;">
        <div style="font-weight:700;font-size:17px;">目前狀態：已確認</div>
      </div>`;

  const participantRows = participants.length
    ? participants.map((p: any, i: number) => `
      <tr>
        <td style="padding:9px 8px;border-bottom:1px solid #e3e8e3;">${i + 1}</td>
        <td style="padding:9px 8px;border-bottom:1px solid #e3e8e3;">${escapeHtml(p.name)}</td>
        <td style="padding:9px 8px;border-bottom:1px solid #e3e8e3;">${escapeHtml(formatDate(p.birthday))}</td>
      </tr>`).join("")
    : `<tr><td colspan="3" style="padding:9px 8px;">—</td></tr>`;

  // 備取者不顯示匯款資訊，避免誤匯款。
  const paymentSectionHtml = isWaitlist
    ? ""
    : `
      <h2 style="font-size:18px;margin:28px 0 10px;">
        ${escapeHtml(settings.payment_section_title)}
      </h2>
      <div style="background:#fbfbf8;border:1px solid #dfe6df;border-radius:14px;padding:16px;">
        ${nl2br(settings.payment_info)}
      </div>`;

  const html = `<!doctype html>
<html lang="zh-Hant">
<body style="margin:0;background:#f7f5ef;font-family:Arial,'Noto Sans TC',sans-serif;color:#2f3a33;line-height:1.7;">
  <div style="max-width:680px;margin:0 auto;padding:28px 16px;">
    <div style="background:#ffffff;border:1px solid #dfe6df;border-radius:20px;overflow:hidden;">
      <div style="padding:26px 28px;background:#e8efe8;">
        <div style="font-size:22px;font-weight:700;">${escapeHtml(settings.sender_name)}</div>
        <div style="margin-top:6px;color:#66756b;">
          ${isWaitlist ? "備取登記通知" : "報名通知"}
        </div>
      </div>

      <div style="padding:26px 28px;">
        <p style="margin-top:0;">${nl2br(settings.intro_text)}</p>

        ${statusNoticeHtml}

        <h2 style="font-size:18px;margin:28px 0 10px;">
          ${escapeHtml(settings.event_section_title)}
        </h2>
        <div style="background:#fbfbf8;border:1px solid #dfe6df;border-radius:14px;padding:16px;">
          <div><strong>活動：</strong>${escapeHtml(event.title)}</div>
          <div><strong>日期：</strong>${escapeHtml(formatDate(event.event_date))}</div>
          <div><strong>時間：</strong>${escapeHtml(timeText)}</div>
          <div><strong>地點：</strong>${escapeHtml(event.location || "—")}</div>
          <div><strong>費用：</strong>${escapeHtml(priceText)}</div>
        </div>

        <h2 style="font-size:18px;margin:28px 0 10px;">
          ${escapeHtml(settings.registration_section_title)}
        </h2>
        <div style="margin-bottom:12px;">
          <div><strong>報名編號：</strong>${escapeHtml(publicReference)}</div>
          <div><strong>報名狀態：</strong>${escapeHtml(statusText(registration.status))}</div>
          <div><strong>聯絡人：</strong>${escapeHtml(registration.name)}</div>
          <div><strong>電話：</strong>${escapeHtml(registration.phone)}</div>
          <div><strong>E-mail：</strong>${escapeHtml(registration.email)}</div>
          <div><strong>LINE ID：</strong>${escapeHtml(registration.line_id || "—")}</div>
          <div><strong>報名人數：</strong>${registration.quantity} 人</div>
          ${registration.note
            ? `<div style="margin-top:8px;"><strong>備註：</strong>${nl2br(registration.note)}</div>`
            : ""}
        </div>

        <table style="width:100%;border-collapse:collapse;border:1px solid #dfe6df;border-radius:12px;overflow:hidden;">
          <thead>
            <tr style="background:#fbfbf8;">
              <th style="text-align:left;padding:9px 8px;">#</th>
              <th style="text-align:left;padding:9px 8px;">參加者姓名</th>
              <th style="text-align:left;padding:9px 8px;">生日</th>
            </tr>
          </thead>
          <tbody>${participantRows}</tbody>
        </table>

        <div style="margin-top:18px;padding:16px;background:#f6f8f6;border:1px solid #dfe6df;border-radius:14px;">
          <div style="font-weight:700;margin-bottom:6px;">查詢我的報名</div>
          <div style="color:#66756b;margin-bottom:10px;">
            可使用上方報名編號搭配本次報名 E-mail，查看目前的報名內容與狀態。
          </div>
          <a
            href="https://booking.weiweipaigu.com/lookup/"
            style="display:inline-block;padding:9px 14px;border-radius:999px;background:#5d7a67;color:#ffffff;text-decoration:none;font-weight:700;"
          >前往查詢報名</a>
        </div>

        ${paymentSectionHtml}

        <h2 style="font-size:18px;margin:28px 0 10px;">
          ${escapeHtml(settings.contact_section_title)}
        </h2>
        <div>${nl2br(settings.contact_info)}</div>

        <div style="margin-top:30px;padding-top:18px;border-top:1px solid #dfe6df;color:#66756b;">
          ${nl2br(settings.footer_text)}
        </div>
      </div>
    </div>
  </div>
</body>
</html>`;

  const statusLines = isWaitlist
    ? [
        `目前狀態：備取${waitlistPosition ? `（第 ${waitlistPosition} 組）` : ""}`,
        "備取不占正式名額，請先不要匯款。",
        "若有名額釋出，會由瑋瑋老師人工判斷是否轉為正取，不會自動遞補。",
      ]
    : isPending
      ? [
          "目前狀態：待付款・名額已暫時保留",
          `付款提醒期限：${formatDateTime(registration.payment_due_at)}`,
          "原則上請於報名後 5 日內完成付款。",
          "逾期未付款者，主辦方得視活動名額與實際聯繫情形手動取消報名並釋出名額。",
        ]
      : ["目前狀態：已確認"];

  const text = [
    `${registration.name} 您好`,
    "",
    `${settings.intro_text}`,
    "",
    ...statusLines,
    "",
    `${settings.event_section_title}`,
    `活動：${event.title}`,
    `日期：${formatDate(event.event_date)}`,
    `時間：${timeText}`,
    `地點：${event.location || "—"}`,
    `費用：${priceText}`,
    "",
    `${settings.registration_section_title}`,
    `報名編號：${publicReference}`,
    `報名狀態：${statusText(registration.status)}`,
    `聯絡人：${registration.name}`,
    `電話：${registration.phone}`,
    `E-mail：${registration.email}`,
    `LINE ID：${registration.line_id || "—"}`,
    `報名人數：${registration.quantity} 人`,
    ...(registration.note ? [`備註：${registration.note}`] : []),
    ...participants.map((p: any, i: number) =>
      `${i + 1}. ${p.name}　${formatDate(p.birthday)}`
    ),
    "",
    "查詢我的報名",
    "https://booking.weiweipaigu.com/lookup/",
    "請使用報名編號搭配本次報名 E-mail 查詢。",
    ...(!isWaitlist
      ? [
          "",
          `${settings.payment_section_title}`,
          `${settings.payment_info}`,
        ]
      : []),
    "",
    `${settings.contact_section_title}`,
    `${settings.contact_info}`,
    "",
    `${settings.footer_text}`,
  ].join("\n");

  try {
    const resendApiKey = Deno.env.get("RESEND_API_KEY");

    if (!resendApiKey) {
      throw new Error("RESEND_API_KEY missing");
    }

    const sendResponse = await fetch(RESEND_ENDPOINT, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${resendApiKey}`,
        "Content-Type": "application/json",
        "Idempotency-Key":
          `confirmation-${registrationId}-${isManual ? crypto.randomUUID() : "auto"}`,
      },
      body: JSON.stringify({
        from: RESEND_FROM,
        to: [registration.email],
        bcc: ["wesker.hung@outlook.com"],
        reply_to: REPLY_TO,
        subject,
        html,
        text,
        tags: [
          {
            name: "type",
            value: isWaitlist ? "waitlist" : "confirmation",
          },
          {
            name: "registration_id",
            value: String(registrationId),
          },
          {
            name: "mode",
            value: isManual ? "manual" : "automatic",
          },
        ],
      }),
    });

    const sendData = await sendResponse.json();

    if (!sendResponse.ok || !sendData?.id) {
      throw new Error(`Resend send failed: ${JSON.stringify(sendData)}`);
    }

    await admin.from("email_logs").insert({
      registration_id: registrationId,
      email_type: "confirmation",
      recipient: registration.email,
      status: "sent",
      provider_message_id: sendData.id ?? null,
      is_manual: isManual,
    });

    return json({
      ok: true,
      provider: "resend",
      registration_id: registrationId,
      recipient: registration.email,
      message_id: sendData.id ?? null,
      manual: isManual,
      registration_status: registration.status,
    });
  } catch (error) {
    const message = error instanceof Error
      ? error.message
      : String(error);

    await admin.from("email_logs").insert({
      registration_id: registrationId,
      email_type: "confirmation",
      recipient: registration.email,
      status: "failed",
      error_message: message.slice(0, 4000),
      is_manual: isManual,
    });

    return json({ ok: false, error: message }, 500);
  }
});