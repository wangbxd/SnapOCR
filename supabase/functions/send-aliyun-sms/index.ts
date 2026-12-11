import { Webhook } from "npm:standardwebhooks@1.0.0";

const host = "dypnsapi.aliyuncs.com";
const algorithm = "ACS3-HMAC-SHA256";
const encoder = new TextEncoder();

function encode(value: string): string {
  return encodeURIComponent(value).replace(/[!'()*]/g, (char) =>
    "%" + char.charCodeAt(0).toString(16).toUpperCase()
  );
}

function hex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function sha256(value: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
}

function mainlandPhone(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  return /^(?:\+?86)?(1[3-9][0-9]{9})$/.exec(value)?.[1];
}

async function sendAliyunSms(phone: string, otp: string, hookId: string): Promise<boolean> {
  const accessKeyId = Deno.env.get("ALIYUN_ACCESS_KEY_ID");
  const accessKeySecret = Deno.env.get("ALIYUN_ACCESS_KEY_SECRET");
  const signName = Deno.env.get("ALIYUN_PNVS_SIGN_NAME");
  const templateCode = Deno.env.get("ALIYUN_PNVS_TEMPLATE_CODE");
  const validMinutes = Deno.env.get("ALIYUN_PNVS_VALID_MINUTES") ?? "5";
  if (!accessKeyId || !accessKeySecret || !signName || !templateCode || !/^[1-9][0-9]?$/.test(validMinutes)) {
    console.error("PNVS configuration is missing or invalid");
    return false;
  }

  const query = Object.entries({
    AutoRetry: "0",
    CountryCode: "86",
    Interval: "60",
    OutId: (await sha256(hookId)).slice(0, 32),
    PhoneNumber: phone,
    ReturnVerifyCode: "false",
    SignName: signName,
    TemplateCode: templateCode,
    TemplateParam: JSON.stringify({ code: otp, min: validMinutes }),
    ValidTime: String(Number(validMinutes) * 60),
  }).sort(([left], [right]) => left < right ? -1 : left > right ? 1 : 0)
    .map(([key, value]) => encode(key) + "=" + encode(value)).join("&");

  const bodyHash = await sha256("");
  const headers: Record<string, string> = {
    host,
    "x-acs-action": "SendSmsVerifyCode",
    "x-acs-content-sha256": bodyHash,
    "x-acs-date": new Date().toISOString().replace(/\.\d{3}Z$/, "Z"),
    "x-acs-signature-nonce": crypto.randomUUID(),
    "x-acs-version": "2017-05-25",
  };
  const signedKeys = Object.keys(headers).sort();
  const signedHeaders = signedKeys.join(";");
  const canonicalHeaders = signedKeys.map((key) => key + ":" + headers[key] + "\n").join("");
  const canonicalRequest = ["POST", "/", query, canonicalHeaders, signedHeaders, bodyHash].join("\n");
  const key = await crypto.subtle.importKey(
    "raw", encoder.encode(accessKeySecret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const signature = hex(await crypto.subtle.sign(
    "HMAC", key, encoder.encode(algorithm + "\n" + await sha256(canonicalRequest)),
  ));
  headers.authorization = algorithm + " Credential=" + accessKeyId + ",SignedHeaders=" + signedHeaders +
    ",Signature=" + signature;

  const response = await fetch("https://" + host + "/?" + query, {
    method: "POST",
    headers,
    signal: AbortSignal.timeout(3000),
    redirect: "error",
  });
  const result = await response.json() as { Code?: unknown; Success?: boolean };
  if (response.ok && result.Code === "OK" && result.Success === true) return true;
  const code = typeof result.Code === "string" && /^[A-Za-z_.-]{1,80}$/.test(result.Code)
    ? result.Code
    : "unknown";
  console.error("PNVS rejected the message", response.status, code);
  return false;
}

function hookError(status: number, message: string): Response {
  return Response.json({ error: { http_code: status, message } }, { status });
}

export async function handleSmsHook(req: Request): Promise<Response> {
  if (req.method !== "POST") return hookError(405, "Method not allowed");
  const secret = Deno.env.get("SEND_SMS_HOOK_SECRET")?.trim();
  if (!secret) {
    console.error("SEND_SMS_HOOK_SECRET is missing");
    return hookError(503, "SMS service unavailable");
  }

  const hookId = req.headers.get("webhook-id");
  if (!hookId) return hookError(401, "Invalid hook signature");
  let payload: { user?: { phone?: unknown }; sms?: { otp?: unknown } } | null;
  try {
    const verifier = new Webhook(secret.replace(/^v1,whsec_/, ""));
    payload = verifier.verify(await req.text(), Object.fromEntries(req.headers)) as typeof payload;
  } catch {
    return hookError(401, "Invalid hook signature");
  }

  const phone = mainlandPhone(payload?.user?.phone);
  const otp = payload?.sms?.otp;
  if (!phone || typeof otp !== "string" || !/^[0-9]{6}$/.test(otp)) {
    return hookError(400, "Expected a mainland China number and six-digit code");
  }
  try {
    if (await sendAliyunSms(phone, otp, hookId)) return Response.json({});
  } catch {
    console.error("PNVS request failed");
  }
  return hookError(502, "SMS delivery request failed");
}

if (import.meta.main) Deno.serve(handleSmsHook);
