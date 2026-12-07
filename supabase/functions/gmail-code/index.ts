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

    if (action === "send") {
      const purpose = String(body.purpose || "");
      const identity = String(body.identity || "").trim();
      let gmail = String(body.gmail || "").trim().toLowerCase();
      if (!purpose) return new Response(JSON.stringify({ data: "missing" }), { headers: cors });

      if (purpose === "notify") {
        const authHeader = request.headers.get("Authorization");
        const client = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
          global: { headers: { Authorization: authHeader || "" } },
        });
        const { data: { user } } = await client.auth.getUser();
        if (!user) return new Response(JSON.stringify({ data: "unauthorized" }), { headers: cors });
        const { data: admin } = await supabase.from("admins").select("user_id").eq("user_id", user.id).maybeSingle();
        if (!admin) return new Response(JSON.stringify({ data: "unauthorized" }), { headers: cors });
        const { data: voters } = await supabase.from("voters").select("gmail").not("gmail", "is", null);
        const recipients = [...new Set((voters || []).map((v: any) => v.gmail).filter(Boolean))];
        if (!recipients.length) return new Response(JSON.stringify({ data: "none" }), { headers: cors });
        await transport.sendMail({
          from: Deno.env.get("GMAIL_USER"),
          bcc: recipients,
          subject: String(body.subject || "Election notification"),
          text: String(body.message || ""),
        });
        return new Response(JSON.stringify({ data: "sent", count: recipients.length }), { headers: cors });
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
    return new Response(JSON.stringify({ data: "error", message: error instanceof Error ? error.message : "Server error" }), {
      status: 500,
      headers: cors,
    });
  }
});
