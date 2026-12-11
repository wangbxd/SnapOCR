import { Webhook } from "npm:standardwebhooks@1.0.0";
import { handleSmsHook } from "./index.ts";

Deno.test("SMS hook verifies requests and forwards only validated Supabase OTPs", async () => {
  const env = {
    SEND_SMS_HOOK_SECRET: "v1,whsec_" + btoa("snapocr-sms-hook-test-secret"),
    ALIYUN_ACCESS_KEY_ID: "test-id",
    ALIYUN_ACCESS_KEY_SECRET: "test-secret",
    ALIYUN_PNVS_SIGN_NAME: "测试签名",
    ALIYUN_PNVS_TEMPLATE_CODE: "test-template",
    ALIYUN_PNVS_VALID_MINUTES: "5",
  };
  const previous = Object.keys(env).map((name) => [name, Deno.env.get(name)] as const);
  for (const [name, value] of Object.entries(env)) Deno.env.set(name, value);
  const originalFetch = globalThis.fetch;
  let deliveries = 0;
  let upstreamOk = true;
  globalThis.fetch = (input, init) => {
    deliveries++;
    const url = new URL(input.toString());
    check(url.hostname === "dypnsapi.aliyuncs.com");
    check(url.searchParams.get("PhoneNumber") === "13000000000");
    check(url.searchParams.get("TemplateParam") === JSON.stringify({ code: "012345", min: "5" }));
    check(url.searchParams.get("ReturnVerifyCode") === "false");
    const headers = new Headers((init as { headers?: HeadersInit } | undefined)?.headers);
    check(headers.get("x-acs-action") === "SendSmsVerifyCode");
    check(headers.get("authorization")?.startsWith("ACS3-HMAC-SHA256 Credential=test-id,"));
    return Promise.resolve(Response.json(
      upstreamOk ? { Code: "OK", Success: true } : { Code: "BUSINESS_LIMIT_CONTROL", Success: false },
    ));
  };

  function check(condition: unknown) {
    if (!condition) throw new Error("Unexpected SMS hook behavior");
  }
  function request(phone = "+8613000000000", otp = "012345", mode = "valid") {
    const body = JSON.stringify({ user: { phone }, sms: { otp } });
    const id = "test-webhook";
    const date = new Date(mode === "expired" ? Date.now() - 600_000 : Date.now());
    const signature = new Webhook(env.SEND_SMS_HOOK_SECRET.replace("v1,whsec_", "")).sign(id, date, body);
    return new Request("http://localhost", {
      method: "POST",
      headers: {
        "webhook-id": id,
        "webhook-timestamp": String(Math.floor(date.getTime() / 1000)),
        "webhook-signature": mode === "invalid" ? "v1,invalid" : signature,
      },
      body,
    });
  }

  try {
    const missing = new Request("http://localhost", { method: "POST", body: "{}" });
    check((await handleSmsHook(missing)).status === 401);
    check((await handleSmsHook(request(undefined, undefined, "invalid"))).status === 401);
    check((await handleSmsHook(request(undefined, undefined, "expired"))).status === 401);
    check((await handleSmsHook(request("+6581234567"))).status === 400);
    check((await handleSmsHook(request(undefined, "12345"))).status === 400);
    check(deliveries === 0);
    const success = await handleSmsHook(request());
    check(success.status === 200 && await success.text() === "{}");
    check(deliveries === 1);
    upstreamOk = false;
    check((await handleSmsHook(request())).status === 502 && deliveries === 2);
  } finally {
    globalThis.fetch = originalFetch;
    for (const [name, value] of previous) {
      if (value === undefined) Deno.env.delete(name);
      else Deno.env.set(name, value);
    }
  }
});
