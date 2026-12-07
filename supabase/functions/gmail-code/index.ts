import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });

  try {
    const body = await request.json();
    const action = body.action;
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    const transport = nodemailer.createTransport({
      host: "smtp.gmail.com",
      port: 465,
      secure: true,
      auth: {
        user: Deno.env.get("GMAIL_USER"),
        pass: Deno.env.get("GMAIL_APP_PASSWORD"),
      },
    });

    const bytes = crypto.getRandomValues(new Uint8Array(4));
    const code = String(100000 + (bytes[0] * 16777216 + bytes[1] * 65536 + bytes[2] * 256 + bytes[3]) % 900000);
    const codeHash = async (value: string) => {
      const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
      return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
    };

    const isAdminRequest = async () => {
      const authHeader = request.headers.get("Authorization");
      const client = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
        global: { headers: { Authorization: authHeader || "" } },
      });
      const { data: { user } } = await client.auth.getUser();
      if (!user) return false;
      const { data: admin } = await supabase.from("admins").select("user_id").eq("user_id", user.id).maybeSingle();
      return !!admin;
    };

    const sendVoterAccessCode = async (voter: { matric: string; gmail: string }) => {
      const { data: previous, error: previousError } = await supabase
        .from("voter_access_codes").select("matric,code_hash,generated_at,sent_at").eq("matric", voter.matric).maybeSingle();
      if (previousError) throw previousError;

      let accessCode = "";
      let hash = "";
      for (let attempt = 0; attempt < 10; attempt++) {
        const bytes = crypto.getRandomValues(new Uint8Array(16));
        let candidate = "";
        for (const byte of bytes) {
          if (byte < 250) candidate += String(byte % 10);
          if (candidate.length === 10) break;
        }
        while (candidate.length < 10) {
          const byte = crypto.getRandomValues(new Uint8Array(1))[0];
          if (byte < 250) candidate += String(byte % 10);
        }
        const candidateHash = await codeHash(candidate);
        const { data: collision, error: collisionError } = await supabase
          .from("voter_access_codes").select("matric").eq("code_hash", candidateHash).maybeSingle();
        if (collisionError) throw collisionError;
        if (!collision) {
          accessCode = candidate;
          hash = candidateHash;
          break;
        }
      }
      if (!accessCode) throw new Error("Could not generate a unique voter access code.");

      const { error: saveError } = await supabase.from("voter_access_codes").upsert({
        matric: voter.matric,
        code_hash: hash,
        generated_at: new Date().toISOString(),
        sent_at: null,
      }, { onConflict: "matric" });
      if (saveError) throw saveError;

      try {
        await transport.sendMail({
          from: Deno.env.get("GMAIL_USER"),
          to: String(voter.gmail).trim(),
          subject: "Your FUTES election voter access code",
          text: `Your personal 10-digit voter access code is ${accessCode}.\n\nUse this code with your matric number and name to access your ballot. This code does not expire. Keep it private and do not forward this email.`,
        });
      } catch (mailError) {
        if (previous) {
          const { error } = await supabase.from("voter_access_codes").upsert(previous, { onConflict: "matric" });
          if (error) console.error("Could not restore the previous voter access code:", error);
        } else {
          const { error } = await supabase.from("voter_access_codes").delete().eq("matric", voter.matric);
          if (error) console.error("Could not remove the unsent voter access code:", error);
        }
        throw mailError;
      }

      const { error: sentError } = await supabase.from("voter_access_codes")
        .update({ sent_at: new Date().toISOString() }).eq("matric", voter.matric);
      if (sentError) throw sentError;
    };

    if (action === "send-pending-voter-codes" || action === "resend-voter-code") {
      if (!await isAdminRequest()) return new Response(JSON.stringify({ data: "unauthorized" }), { status: 403, headers: cors });

      const resendMatric = String(body.matric || "").trim();
      const isResend = action === "resend-voter-code";
      if (isResend && !resendMatric) return new Response(JSON.stringify({ data: "missing" }), { headers: cors });
      let voters: { matric: string; gmail: string | null }[] = [];
      if (isResend) {
        const { data, error } = await supabase.from("voters").select("matric,gmail").eq("matric", resendMatric).maybeSingle();
        if (error) throw error;
        if (!data) return new Response(JSON.stringify({ data: "unknown" }), { headers: cors });
        if (!String(data.gmail || "").trim()) return new Response(JSON.stringify({ data: "no_email" }), { headers: cors });
        voters = [data];
      } else {
        const { data, error } = await supabase.from("voters").select("matric,gmail").order("matric");
        if (error) throw error;
        voters = data || [];
      }

      const { data: codes, error: codesError } = await supabase.from("voter_access_codes").select("matric,sent_at");
      if (codesError) throw codesError;
      const sentMatric = new Set((codes || []).filter((entry: { sent_at: string | null }) => entry.sent_at).map((entry: { matric: string }) => entry.matric));
      const recipients = voters.filter((voter) => String(voter.gmail || "").trim() && (isResend || !sentMatric.has(voter.matric)));
      const skipped = voters.filter((voter) => !String(voter.gmail || "").trim()).length;
      const alreadySent = isResend ? 0 : voters.length - skipped - recipients.length;
      if (!recipients.length) {
        return new Response(JSON.stringify({
          data: alreadySent ? "already_sent" : "none",
          skipped,
          alreadySent,
        }), { headers: cors });
      }

      let sent = 0;
      let failed = 0;
      for (const voter of recipients) {
        try {
          await sendVoterAccessCode({ matric: voter.matric, gmail: String(voter.gmail).trim() });
          sent++;
        } catch (error) {
          console.error("Could not send voter access code email:", error);
          failed++;
        }
      }
      return new Response(JSON.stringify({
        data: failed ? "partial" : "sent",
        sent,
        failed,
        skipped,
        alreadySent,
      }), { headers: cors });
    }

    if (action === "send") {
      const purpose = String(body.purpose || "");
      const identity = String(body.identity || "").trim();
      let gmail = String(body.gmail || "").trim().toLowerCase();
      if (!purpose) return new Response(JSON.stringify({ data: "missing" }), { headers: cors });

      if (purpose === "notify") {
        if (!await isAdminRequest()) return new Response(JSON.stringify({ data: "unauthorized" }), { status: 403, headers: cors });
        const { data: voters, error: voterError } = await supabase.from("voters").select("gmail").not("gmail", "is", null);
        if (voterError) throw voterError;
        const recipients = [...new Set((voters || []).map((v: { gmail: string | null }) => String(v.gmail || "").trim().toLowerCase()).filter(Boolean))];
        if (!recipients.length) return new Response(JSON.stringify({ data: "none" }), { headers: cors });
        const subject = String(body.subject || "Election notification");
        const message = String(body.message || "");
        const messageHash = await codeHash(subject + "\0" + message);
        const { data: deliveries, error: deliveryError } = await supabase.from("voter_notification_deliveries")
          .select("recipient").eq("message_hash", messageHash);
        if (deliveryError) throw deliveryError;
        const alreadySent = new Set((deliveries || []).map((delivery: { recipient: string }) => delivery.recipient));
        const pending = recipients.filter((recipient) => !alreadySent.has(recipient));
        let sent = 0;
        let failed = 0;
        for (const recipient of pending) {
          try {
            await transport.sendMail({
              from: Deno.env.get("GMAIL_USER"),
              to: recipient,
              subject,
              text: message,
            });
            const { error } = await supabase.from("voter_notification_deliveries").upsert({
              recipient,
              message_hash: messageHash,
              sent_at: new Date().toISOString(),
            }, { onConflict: "recipient,message_hash", ignoreDuplicates: true });
            if (error) throw error;
            sent++;
          } catch (sendError) {
            console.error("Could not send election notification:", sendError);
            failed++;
          }
        }
        const skipped = recipients.length - pending.length;
        return new Response(JSON.stringify({
          data: failed ? "partial" : sent ? "sent" : "already_sent",
          sent,
          failed,
          skipped,
        }), { headers: cors });
      }

      if (!identity || !gmail && purpose === "voter") return new Response(JSON.stringify({ data: "missing" }), { headers: cors });

      if (purpose === "voter") {
        const { data } = await supabase.from("voters").select("gmail").eq("matric", identity).maybeSingle();
        if (!data || String(data.gmail || "").toLowerCase() !== gmail.toLowerCase()) {
          return new Response(JSON.stringify({ data: "unknown" }), { headers: cors });
        }
      } else if (purpose === "committee") {
        const authHeader = request.headers.get("Authorization");
        const client = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
          global: { headers: { Authorization: authHeader || "" } },
        });
        const { data: { user } } = await client.auth.getUser();
        if (!user) return new Response(JSON.stringify({ data: "unauthorized" }), { headers: cors });
        const { data: admin } = await supabase.from("admins").select("gmail").eq("user_id", user.id).maybeSingle();
        if (!admin?.gmail) return new Response(JSON.stringify({ data: "unknown" }), { headers: cors });
        gmail = String(admin.gmail).trim();
      }

      await supabase.from("verification_codes").insert({
        purpose,
        identity,
        code_hash: await codeHash(code),
        recipient: gmail,
        expires_at: new Date(Date.now() + 10 * 60 * 1000).toISOString(),
      });
      await transport.sendMail({
        from: Deno.env.get("GMAIL_USER"),
        to: gmail,
        subject: "Your FUTES election verification code",
        text: `Your verification code is ${code}. It expires in 10 minutes.`,
      });
      return new Response(JSON.stringify({ data: "sent" }), { headers: cors });
    }

    if (action === "verify") {
      const purpose = String(body.purpose || "");
      const identity = String(body.identity || "");
      const code = String(body.code || "").trim();
      if (!purpose || !identity || !/^\d{6}$/.test(code)) {
        return new Response(JSON.stringify({ data: "invalid" }), { headers: cors });
      }
      const { data } = await supabase.rpc("verify_email_code", { purpose, identity, code });
      return new Response(JSON.stringify({ data: data || "invalid" }), { headers: cors });
    }

    if (action === "reset-request") {
      const username = String(body.username || "").trim().toLowerCase();
      const gmail = String(body.gmail || "").trim().toLowerCase();
      if (!username || !gmail) return new Response(JSON.stringify({ data: "missing" }), { headers: cors });
      const { data: admin } = await supabase.from("admins").select("user_id,gmail").eq("username", username).maybeSingle();
      if (!admin || String(admin.gmail || "").toLowerCase() !== gmail) return new Response(JSON.stringify({ data: "unknown" }), { headers: cors });
      await supabase.from("verification_codes").insert({
        purpose: "reset",
        identity: username,
        code_hash: await codeHash(code),
        recipient: gmail,
        expires_at: new Date(Date.now() + 10 * 60 * 1000).toISOString(),
      });
      await transport.sendMail({
        from: Deno.env.get("GMAIL_USER"),
        to: gmail,
        subject: "Password reset code",
        text: `Your password reset code is ${code}. It expires in 10 minutes.`,
      });
      return new Response(JSON.stringify({ data: "sent" }), { headers: cors });
    }

    if (action === "reset") {
      const username = String(body.username || "").trim().toLowerCase();
      const code = String(body.code || "").trim();
      const password = String(body.password || "");
      if (!/^\d{6}$/.test(code) || password.length < 8) return new Response(JSON.stringify({ data: "invalid" }), { headers: cors });
      const verified = await supabase.rpc("verify_email_code", { purpose: "reset", identity: username, code });
      if (verified.data !== "ok") return new Response(JSON.stringify({ data: verified.data || "invalid" }), { headers: cors });
      const { data: admin } = await supabase.from("admins").select("user_id").eq("username", username).maybeSingle();
      if (!admin) return new Response(JSON.stringify({ data: "unknown" }), { headers: cors });
      const { error } = await supabase.auth.admin.updateUserById(admin.user_id, { password });
      if (error) return new Response(JSON.stringify({ data: "error", message: error.message }), { headers: cors });
      return new Response(JSON.stringify({ data: "ok" }), { headers: cors });
    }

    return new Response(JSON.stringify({ data: "unknown_action" }), { headers: cors });
  } catch (error) {
    console.error("gmail-code error:", error);
    return new Response(JSON.stringify({ data: "error", message: error instanceof Error ? error.message : "Server error" }), {
      status: 500,
      headers: cors,
    });
  }
});
