# llama DNS failures and prompt evaluation cancellation

## Findings

The server log shows cancellations about 300 seconds apart.
They occur at the following times:

```text
06:32.937 -> 11:32.938 -> 16:33.006
```

The committed configuration sets
`timeoutMs: 300_000`.
`runAI` aborts its HTTP request when that deadline expires.
The server is still evaluating prompts at 83–95 tokens/second when cancelled.
The log contains prompt evaluation, not completed response generation.
This strongly suggests that a client deadline caused these cancellations.
It does not explain a separate Windows DNS error (11001).

A DNS failure occurs before connection establishment. A request already being
processed by llama-server has passed name resolution. To tell whether DNS failed
on a later request, match the client error with the server logs.
Do not label the 300-second abort as a DNS failure.
A successful later health check is not proof that DNS worked
at the original failure time.

## Changes

- Bundled local-server configuration: 600,000 ms total request deadline.
  An existing deployed configuration must be edited separately. The built-in
  default remains unchanged. `timeoutMs: 0` disables the application deadline.
- Retry explicit DNS failures at most twice, after 1 and 2 seconds. The retries
  share the original deadline and external abort signal. Persistent failures
  retain the original cause chain and BackendUnavailable classification.
- Do not retry TLS, TCP or generic fetch errors.
  Do not retry HTTP responses or body-read failures.
  The server may already have received the request.
- Distribution assets are regenerated from their source.

## Diagnostic option

Set `aiLogLevel: "debug"` in the configuration used by the command. The default
is `off`. Logs go to stderr and include:

- client request UUID and UTC timestamp
- elapsed milliseconds, backend and total timeout
- input character counts
- endpoint origin (without userinfo or query)
- HTTP headers/status and body completion
- DNS retry count/delay
- failure category

Prompt and response text are omitted.
Existing error messages retain the underlying fetch cause chain. The UUID is
client-local and is not llama-server's task ID.

## Verification on Windows / avalon

Set `timeoutMs: 600_000` in the configuration the command actually uses.
This includes `--config` overrides. Check for command-specific timeout overrides.
If a prompt still exceeds this budget, reduce the prompt or batch size.
Alternatively, explicitly use `timeoutMs: 0`.
Do not automatically retry the same expensive request.

To isolate LAN name resolution, first confirm that avalon still has its address.
Then temporarily use `llamaEndpoint: "http://192.168.14.108:8080/"`. Reserve the address via DHCP before making this permanent.
At the time of failure, capture both:

```powershell
[System.Net.Dns]::GetHostAddresses("avalon")
curl.exe --max-time 10 http://192.168.14.108:8080/health
```

If direct IP succeeds while name lookup fails, repair LAN DNS or use the
reserved address. These changes mitigate transient DNS failures but do not
repair an incorrectly configured resolver. Validation against the user's
Windows resolver and actual llama-server is required after deployment.
