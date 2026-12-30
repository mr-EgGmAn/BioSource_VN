import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const htmlEscapes: Record<string, string> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#39;",
};

function respond(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function escapeHtml(value: unknown): string {
  return String(value ?? "").replace(/[&<>"']/g, (character) => htmlEscapes[character]);
}

function constantTimeEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const a = encoder.encode(left);
  const b = encoder.encode(right);
  let difference = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let i = 0; i < length; i++) difference |= (a[i % (a.length || 1)] ?? 0) ^ (b[i % (b.length || 1)] ?? 0);
  return difference === 0;
}

function renderEmail(template: string, payload: Record<string, unknown>) {
  const templates: Record<string, { subject: string; text: string; html: string }> = {
    order_created: {
      subject: "New order request",
      text: `A buyer submitted order ${String(payload.order_id ?? "")}.`,
      html: `<p>A buyer submitted order <strong>${escapeHtml(payload.order_id)}</strong>.</p>`,
    },
    order_status_changed: {
      subject: "Order status update",
      text: `Order ${String(payload.order_id ?? "")} is now ${String(payload.status ?? "")}.`,
      html: `<p>Order <strong>${escapeHtml(payload.order_id)}</strong> is now <strong>${escapeHtml(payload.status)}</strong>.</p>`,
    },
    sample_request_created: {
      subject: "New sample request",
      text: `A buyer submitted sample request ${String(payload.sample_request_id ?? "")}.`,
      html: `<p>A buyer submitted sample request <strong>${escapeHtml(payload.sample_request_id)}</strong>.</p>`,
    },
    rfq_created: {
      subject: "New request for quotation",
      text: `A new RFQ is open: ${String(payload.title ?? "")} (${String(payload.rfq_id ?? "")}).`,
      html: `<p>A new RFQ is open: <strong>${escapeHtml(payload.title)}</strong> (${escapeHtml(payload.rfq_id)}).</p>`,
    },
    rfq_quote_created: {
      subject: "New supplier quote for your RFQ",
      text: `A supplier submitted a quote for RFQ ${String(payload.rfq_id ?? "")}.`,
      html: `<p>A supplier submitted a quote for RFQ <strong>${escapeHtml(payload.rfq_id)}</strong>.</p>`,
    },
    pool_participant_created: {
      subject: "A buyer joined a group-buy pool",
      text: `A buyer joined pool ${String(payload.pool_id ?? "")}.`,
      html: `<p>A buyer joined pool <strong>${escapeHtml(payload.pool_id)}</strong>.</p>`,
    },
    pool_status_changed: {
      subject: "Group-buy pool status update",
      text: `Pool ${String(payload.pool_id ?? "")} is now ${String(payload.status ?? "")}.`,
      html: `<p>Pool <strong>${escapeHtml(payload.pool_id)}</strong> is now <strong>${escapeHtml(payload.status)}</strong>.</p>`,
    },
  };
  return templates[template];
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const authorization = request.headers.get("Authorization") ?? "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (!serviceKey || !token || !constantTimeEqual(token, serviceKey)) {
    return respond({ error: "Service authorization required" }, 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const resendKey = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("EMAIL_FROM");
  if (!supabaseUrl || !resendKey || !from) return respond({ error: "Email service is not configured" }, 503);

  const supabase = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  try {
    const { data: jobs, error: claimError } = await supabase.rpc("claim_email_outbox", { p_limit: 20 });
    if (claimError) throw claimError;
    let sent = 0;
    let failed = 0;
    let rescheduleFailed = 0;

    for (const job of jobs ?? []) {
      try {
        const { data: userData, error: userError } = await supabase.auth.admin.getUserById(job.recipient_user_id);
        const email = userData.user?.email;
        if (userError || !email) throw new Error("Recipient has no deliverable email address");
        const rendered = renderEmail(job.template, job.payload ?? {});
        if (!rendered) throw new Error("Unsupported email template");

        const response = await fetch("https://api.resend.com/emails", {
          method: "POST",
          headers: { Authorization: `Bearer ${resendKey}`, "Content-Type": "application/json" },
          body: JSON.stringify({ from, to: [email], ...rendered }),
        });
        if (!response.ok) throw new Error(`Email provider returned HTTP ${response.status}`);

        const { error: updateError } = await supabase.from("email_outbox")
          .update({ status: "sent", sent_at: new Date().toISOString(), locked_at: null, last_error: null })
          .eq("id", job.id)
          .eq("status", "processing");
        if (updateError) throw updateError;
        sent++;
      } catch (error) {
        const message = error instanceof Error ? error.message : "Email delivery failed";
        const delaySeconds = Math.min(3600, 30 * (2 ** Math.max(0, job.attempts - 1)));
        const { error: retryError } = await supabase.from("email_outbox").update({
          status: "failed",
          locked_at: null,
          last_error: message.slice(0, 500),
          next_attempt_at: new Date(Date.now() + delaySeconds * 1000).toISOString(),
        }).eq("id", job.id).eq("status", "processing");
        if (retryError) {
          console.error("Could not reschedule email outbox item", job.id, retryError);
          rescheduleFailed++;
        }
        failed++;
      }
    }
    return respond({ claimed: jobs?.length ?? 0, sent, failed, reschedule_failed: rescheduleFailed });
  } catch (error) {
    console.error("Email dispatch failed", error);
    return respond({ error: "Email dispatch failed" }, 500);
  }
});
