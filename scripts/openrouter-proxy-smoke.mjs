import { pathToFileURL } from "node:url";

export async function checkOpenRouterProxy(environment, fetchImplementation = fetch) {
  let endpoint;
  try {
    endpoint = new URL(environment.OPENROUTER_ENDPOINT);
  } catch {
    throw new Error("A valid OPENROUTER_ENDPOINT is required.");
  }
  if (endpoint.protocol !== "https:"
      || !endpoint.hostname.endsWith(".workers.dev")
      || endpoint.pathname !== "/v1/chat/completions"
      || endpoint.username || endpoint.password || endpoint.search || endpoint.hash) {
    throw new Error("Smoke tests require an HTTPS workers.dev chat endpoint without credentials or query parameters.");
  }
  const token = environment.OPENROUTER_PROXY_AUTH_TOKEN;
  if (typeof token !== "string" || token.trim().length < 32) {
    throw new Error("A production proxy token of at least 32 characters is required.");
  }

  // Fixed synthetic text only: this tool never reads an input document.
  const body = JSON.stringify({
    model: "google/gemini-2.5-flash-lite",
    messages: [{ role: "user", content: "Reply with exactly OK." }],
    max_tokens: 16,
    temperature: 0,
  });
  const request = headers => ({
    method: "POST", headers, body, redirect: "error",
    signal: AbortSignal.timeout(60_000),
  });

  let denied;
  try {
    denied = await fetchImplementation(endpoint, request({ "Content-Type": "application/json" }));
  } catch {
    throw new Error("Unauthenticated smoke request could not complete.");
  }
  await denied.body?.cancel().catch(() => {});
  if (denied.status !== 401) {
    throw new Error(`Unauthenticated smoke request returned HTTP ${denied.status}; expected 401.`);
  }

  let result;
  try {
    result = await fetchImplementation(endpoint, request({
      "Content-Type": "application/json",
      Authorization: `Bearer ${token.trim()}`,
    }));
  } catch {
    throw new Error("Authenticated smoke request could not complete.");
  }
  if (!result.ok) {
    await result.body?.cancel().catch(() => {});
    throw new Error(`Authenticated smoke request returned HTTP ${result.status}.`);
  }
  let payload;
  try {
    payload = await result.json();
  } catch {
    throw new Error("Authenticated smoke response was not JSON.");
  }
  const content = payload?.choices?.[0]?.message?.content;
  if (typeof content !== "string" || content.trim() !== "OK") {
    throw new Error("Authenticated smoke response did not contain the expected synthetic answer.");
  }
  return { unauthenticatedStatus: denied.status, authenticatedStatus: result.status, passed: true };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log(JSON.stringify(await checkOpenRouterProxy(process.env)));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
