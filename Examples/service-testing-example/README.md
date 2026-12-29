# service-testing-example

Tests a server from the outside with [TestingBridge](../../Documentation/TestingBridge.md). Each test case gets its own running server, on its own port, with an empty data directory.

```swift
@Suite(.server(.kvServer))
struct KVServerTests {

    @Test func expiresKeys() async throws {
        let server = try TestServer.current
        let kv = try await KVClient.connect()
        try await kv.set("session", "abc", expiringAfter: .milliseconds(300))
        try await requireEventually("The session expires", holds: server.process.holds) {
            try await kv.get("session") == nil
        }
    }
}
```

```sh
xcrun swift test
Scripts/debug-demo.sh    # LLDB stops the server mid-request, and the test waits
```

## What's in it

- **`KVServer`** is the server under test: a small key-value store that speaks a line protocol over TCP.
- **`ServiceDriver`** leases a port, launches the server, and sends requests.
- **`ServiceTesting`** adds the `.server` trait and `TestServer.current`.

## Testing your own server

`ServiceDriver` and `ServiceTesting` work with any server that takes a port and answers each request with one reply. Tell them how to start yours:

```swift
extension ServerExecutable {

    static let myServer = ServerExecutable(
        name: "my-server",
        path: URL(fileURLWithPath: "/path/to/my-server")
    ) { slot in
        ["--port", "\(slot.port)", "--data-dir", slot.dataDirectory.path]
    }
}
```

Messages are lines of text by default. Pass `framing: .lengthPrefixed` when connecting for binary protocols, or supply your own `MessageFraming`. [`KVClient`](Tests/KVServerTests/KVClient.swift) shows a typed client on top.

## What a failure looks like

```
✘ Test crash() recorded an issue at KVServerTests.swift:144:33
  kv-server (pid 16694, port 7401) was killed by SIGABRT while answering `DEBUG CRASH`.
  Last lines of server.log:
  [   0.000] listening on 127.0.0.1:7401 (pid 16694)
  [   0.021] :59764 INCR visits → :1
  [   0.021] crashing, as requested
```

The full log and a transcript of every request are attached. To see it yourself:

```sh
SERVICEDRIVER_DEMO_FAILURES=1 xcrun swift test --filter FailureDemoTests
```

## Settings

| Variable | Meaning | Default |
|---|---|---|
| `SERVICEDRIVER_POOL_SIZE` | Servers running at once | 4 |
| `SERVICEDRIVER_PORT_BASE` | First port | 7400 |
| `SERVICEDRIVER_TIMEOUT` | Seconds to wait for a reply | 5 |
| `SERVICEDRIVER_DEBUG_SERVER` | `1` launches the server waiting for a debugger | off |
| `SERVICEDRIVER_ATTACH_TIMEOUT` | Seconds to wait for one | 300 |
