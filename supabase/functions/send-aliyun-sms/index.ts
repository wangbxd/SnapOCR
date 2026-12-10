// Supabase Auth "Send SMS Hook" -> Aliyun Dysmsapi (阿里云短信服务)
// Deploy with: supabase functions deploy send-aliyun-sms --no-verify-jwt

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";

interface SupabaseSmsHookPayload {
  user?: {
    phone?: string;
  };
  sms?: {
    otp?: string;
  };
}

function percentEncode(str: string): string {
  return encodeURIComponent(str)
    .replace(/!/g, "%21")
    .replace(/'/g, "%27")
    .replace(/\(/g, "%28")
    .replace(/\)/g, "%29")
    .replace(/\*/g, "%2A")
    .replace(/%7E/g, "~");
}

async function hmacSha1Base64(secret: string, message: string): Promise<string> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-1" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(message));
  const bytes = new Uint8Array(signature);
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function formatAliyunPhone(rawPhone: string): string {
  const cleaned = rawPhone.replace(/\s+/g, "");
  // Aliyun mainland China SMS expects 11-digit phone without +86 prefix
  if (cleaned.startsWith("+86")) {
    return cleaned.slice(3);
  }
  if (cleaned.startsWith("86") && cleaned.length === 13) {
    return cleaned.slice(2);
  }
  return cleaned;
}

async function sendAliyunSms(phone: string, otp: string): Promise<Record<string, unknown>> {
  const accessKeyId = Deno.env.get("ALIYUN_ACCESS_KEY_ID") ?? "";
  const accessKeySecret = Deno.env.get("ALIYUN_ACCESS_KEY_SECRET") ?? "";
  const signName = Deno.env.get("ALIYUN_SMS_SIGN_NAME") ?? "";
  const templateCode = Deno.env.get("ALIYUN_SMS_TEMPLATE_CODE") ?? "";

  if (!accessKeyId || !accessKeySecret || !signName || !templateCode) {
    throw new Error("Missing Aliyun SMS secrets (ALIYUN_ACCESS_KEY_ID / SECRET / SIGN_NAME / TEMPLATE_CODE)");
  }

  const timestamp = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const params: Record<string, string> = {
    AccessKeyId: accessKeyId,
    Action: "SendSms",
    Format: "JSON",
    PhoneNumbers: formatAliyunPhone(phone),
    RegionId: "cn-hangzhou",
    SignName: signName,
    SignatureMethod: "HMAC-SHA1",
    SignatureNonce: crypto.randomUUID(),
    SignatureVersion: "1.0",
    TemplateCode: templateCode,
    TemplateParam: JSON.stringify({ code: otp }),
    Timestamp: timestamp,
    Version: "2017-05-25",
  };

  const sortedKeys = Object.keys(params).sort();
  const canonicalQuery = sortedKeys
    .map((key) => `${percentEncode(key)}=${percentEncode(params[key])}`)
    .join("&");

  const stringToSign = `POST&%2F&${percentEncode(canonicalQuery)}`;
  const signature = await hmacSha1Base64(`${accessKeySecret}&`, stringToSign);
  const body = `Signature=${percentEncode(signature)}&${canonicalQuery}`;

  const response = await fetch("https://dysmsapi.aliyuncs.com/", {
    method: "POST",
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body,
  });

  const result = (await response.json()) as Record<string, unknown>;
  if (!response.ok || result.Code !== "OK") {
    throw new Error(`Aliyun SMS failed: ${JSON.stringify(result)}`);
  }
  return result;
}

serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { "Content-Type": "application/json" },
    });
  }

  try {
    // Optional shared secret check when configured in Supabase Auth Hooks
    const expectedHookSecret = Deno.env.get("SEND_SMS_HOOK_SECRET");
    if (expectedHookSecret) {
      const authHeader = req.headers.get("authorization") ?? "";
      const webhookSig = req.headers.get("webhook-signature") ?? "";
      if (!authHeader.includes(expectedHookSecret) && !webhookSig) {
        return new Response(JSON.stringify({ error: "Unauthorized hook call" }), {
          status: 401,
          headers: { "Content-Type": "application/json" },
        });
      }
    }

    const payload = (await req.json()) as SupabaseSmsHookPayload;
    const phone = payload.user?.phone;
    const otp = payload.sms?.otp;

    if (!phone || !otp) {
      return new Response(JSON.stringify({ error: "Missing user.phone or sms.otp in payload" }), {
        status: 400,
        headers: { "Content-Type": "application/json" },
      });
    }

    const aliyunResp = await sendAliyunSms(phone, otp);
    return new Response(JSON.stringify({ ok: true, bizId: aliyunResp.BizId }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return new Response(
      JSON.stringify({
        error: {
          http_code: 500,
          message,
        },
      }),
      {
        status: 500,
        headers: { "Content-Type": "application/json" },
      },
    );
  }
});
