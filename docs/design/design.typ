#import ".render/designlib.typ": *

#let title = [HTTP Gun]
#let accent = "teal"

#let facts(headers, rows) = md-table(headers.len(), headers + rows.flatten())

#let body = [
  #section(title: "Foundation", lead: "Generic HTTP exchanges with explicit ownership.", body: [
    #goal(title: "One client serves ordinary and composed HTTP calls")[
      HTTP Gun supplies Erlang/OTP applications with binary HTTP requests, process-owned response streams, finite collection, connection reuse, deterministic offline playback and explicit live recording. Ordinary applications and provider clients use the same public interface.
    ]
    #goal(title: "Failure preserves decisions the caller must make")[
      Request failures retain typed causes, conservative submission evidence and available response facts. The caller decides status semantics, application retry, framing and external effect reconciliation.
    ]
    #no-goal(title: "Application effects remain outside HTTP ownership")[
      HTTP Gun owns no provider outcome, workflow continuation, agent checkpoint, transfer recovery, business idempotency, automatic request retry or ambient cookie/cache policy.
    ]
    #no-goal(title: "Gun and Cowlib own wire parsing")[
      The package supplies no custom HTTP/TLS parser, dependency patch, WebSocket API, HTTP/3 API or server framework. It claims no bound on total VM memory or allocations that precede its admission checks.
    ]
    #invariant(title: "An admitted invocation performs one attempt", enforcement: "mechanism")[
      HTTP Gun never resubmits after invoking Gun's request API. Gun reconnection retry is disabled. Preparing a replacement unused connection before submission preserves the original attempt.
    ]
    #invariant(title: "One process owns each body cursor", enforcement: "mechanism")[
      A body actor serializes every read, deadline and close over one cursor. Only the process that opened the response may read it. Every copied body capability targets that actor.
    ]
    #invariant(title: "Every live connection has an admitted address set", enforcement: "mechanism")[
      Every new live connection uses a checked IP tuple and original TLS identity. Client and view policies intersect. No replacement connection bypasses address admission or silently falls back to Gun DNS.
    ]
    #invariant(title: "Fixtures never trigger a live fallback", enforcement: "mechanism")[
      Script and cassette playback are offline. Missing, corrupt, incompatible, mismatched and exhausted inputs remain explicit failures.
    ]
    #principle(title: "Keep state and policy in Gleam")[
      Gleam owns configuration, admission, pool state, body state, batch scheduling, matching, codecs, recorder coordination and filesystem policy. Foreign code binds Gun events and genuinely missing runtime/filesystem primitives. #adr(1)
    ]
    #principle(title: "State limits at the boundary that enforces them")[
      Message credit, post-parse header checks, retained-body limits and encoded fixture budgets describe different resources. A limit on admitted values must not be presented as a parser or whole-stack allocation guarantee.
    ]
    #principle(title: "Expose independent completion authorities")[
      HTTP completion, application consumption, local cancellation, observer delivery and recording publication remain separate facts. A failure in one does not invent success or failure in another.
    ]
  ])

  #pagebreak(weak: true)
  #pending-ledger(
      pending-entry(title: "Streamed upload producer contract", kind: "build", since: "2026-09-29", adr: 9)[
        Retain bounded producer demand, finish/abort, early response, producer failure and request replayability. Buffered uploads are the current path. An arbitrary enumerable is insufficient evidence of backpressure.
      ],
      pending-entry(title: "Explicit redirect and decompression policies", kind: "build", since: "2026-09-29", adr: 9)[
        Redirects require hop/deadline bounds, method/body transitions, origin/downgrade policy and credential stripping. Decompression requires encoded and decoded limits, incremental expansion bounds and truthful response headers.
      ],
      pending-entry(title: "Proxy route and credential identity", kind: "build", since: "2026-09-29", adr: 9)[
        Retain explicit proxy routing and tunnel/proxy credentials in connection keys. Every supported path requires independent destination, TLS and lifecycle tests.
      ],
      pending-entry(title: "Optional cookie cache and SSE helpers", kind: "build", since: "2026-09-29", adr: 9)[
        Cookie/cache adapters have caller-owned policy, storage, capacity and lifetime. A generic SSE helper is pure framing over HTTP bytes. Provider framing remains in its provider package until this helper exists.
      ],
      pending-entry(title: "Choose crash-durable fixture publication", kind: "ruling", since: "2026-10-06", adr: 5)[
        Atomic visibility is implemented. A power-loss durability promise would require file and directory synchronization with explicit supported-platform semantics. It has no accepted implementation contract.
      ],
      pending-entry(title: "Resolve recording cleanup promise strength", kind: "ruling", since: "2026-10-06", adr: 10)[
        Abort and failure attempt staging removal. The implementation ignores removal failures and can return while a blocked writer's cleaner waits. The public contract is either best-effort cleanup or typed cleanup completion; the owner has not ruled.
      ],
      pending-entry(title: "Check carried-over native claims against code", kind: "verify", since: "2026-10-17")[
        The native assumption inventory and the destination and offline-playback rules were carried over from the retired usage, testing and dependency-upgrade guides. The compiled usage examples exercise the public paths. The stated native assumptions and those rules have not been compared with the source; the default-settings table has been compared with `config.default()` and the pool, codec, script, batch and recorder limits.
      ],
  )

  #pagebreak(weak: true)
  #section(title: "System at a glance", lead: "One HTTP exchange context with separate invariant owners.", body: [
    #points(
      [The context contains client lifecycle, admission and destination checking, pool leasing, body ownership, collection and batching, playback and recording, observations and foreign boundaries. Their shared exchange vocabulary earns one context.],
      [The pool owns capacity and scheduling. A body actor owns response progress. A recorder owns capture ordering and publication. Those owners exchange typed messages without sharing mutable state.],
    )
    #diagram(altitude: "L3", viewpoint: "runtime", title: "Runtime ownership and calls", caption: [Request data flows to its body owner; response messages never use the HTTP caller as Gun's reply target.], nodes: (
      (id: "app", label: "Application", kind: "actor", external: true),
      (id: "pool", label: "Client pool", kind: "aggregate", tint: "teal"),
      (id: "prep", label: "Preparation jobs", kind: "component", tint: "teal"),
      (id: "body", label: "Body owner", kind: "aggregate", tint: "teal"),
      (id: "gun", label: "Gun connection", kind: "external-system"),
      (id: "rec", label: "Recorder", kind: "aggregate", tint: "teal"),
      (id: "obs", label: "Sinal / application handlers", kind: "external-system"),
    ), edges: (
      (from: "app", to: "pool", relation: "call", label: "open / send / batch"),
      (from: "pool", to: "prep", relation: "call", label: "DNS / H1 readiness"),
      (from: "pool", to: "body", relation: "call", label: "lease + start"),
      (from: "body", to: "gun", relation: "call", label: "submit / credit / cancel"),
      (from: "app", to: "body", relation: "call", label: "read / close"),
      (from: "body", to: "rec", relation: "dataflow", label: "acknowledged observations"),
      (from: "pool", to: "obs", relation: "pubsub", label: "admission milestones"),
      (from: "body", to: "obs", relation: "pubsub", label: "HTTP milestones"),
    ))
    #facts(([Unit], [Authority and public boundary], [Children]), (
      ([Client], [`config`, `start`, `supervised`, `named`, views, `stop`], [Configuration; view composition; client lifecycle]),
      ([Admission and pool], [Request validity, destination decisions and lease membership], [Origin queue; resolution; H1 readiness; H2 capacity; release]),
      ([Body], [`open`, `with_response`, `body.next`, `next_within`, `close`], [Head admission; demand; byte retention; terminal delivery; cleanup]),
      ([Collection], [`send`, `body.collect`, `batch`], [Per-response overflow; shared batch budget; bounded workers]),
      ([Fixtures], [`testing`, `cassette`, `redaction`], [Match keys; playback verdict; schema; stored-form redaction; capture reservations; writer; finalization; publication]),
      ([Observation], [`telemetry`, client labels and correlation], [Milestones; delivery mode; application forwarders]),
      ([Foreign boundary], [Gun/OTP and filesystem operations], [Event decoding; typed causes; atomics; time; scope cleanup; upgrade audit]),
    ))
    #points(
      [Deployment is one Erlang/OTP application with client-local actors and native Gun connections. There is no service endpoint, external database or deployment topology to configure. A cassette is an optional filesystem artifact rather than shared runtime storage.],
      [Applications translate HTTP results into LLM, MCP, OIDC or business vocabularies. HTTP Gun imports none of those packages. Sinal supplies correlation and observation delivery; file_streams and simplifile supply filesystem mechanisms.],
    )
  ])

  #section(title: "Local model", lead: "Values, authorities and state links within the HTTP exchange context.", body: [
    #subsection(title: "Values and refinements", [
      #facts(([Value], [Meaning and refinement], [Ownership]), (
        ([Request], [`Request(BitArray)` preserves method, scheme, host, port, target, ordered headers and whole body bytes. Construction is pure.], [Caller authors; admission validates]),
        ([Response], [Final status and ordered duplicate headers plus a body capability or collected bytes. Trailers remain separate. Non-success statuses remain data. Header and trailer names and values are text: bytes a peer sent that are not UTF-8 are read as ISO-8859-1, and UTF-8 is kept as sent.], [Body owner observes]),
        ([Origin], [Lowercase unbracketed host, effective 80/443 or explicit port, TLS choice. Port is 1–65535.], [Pool derives at validation]),
        ([Config and view], [Opaque immutable configuration and per-handle overrides. A view contains optional timeout, deadline, idle bound, cancellation, body limit, policies and correlation.], [Caller authors; client startup validates config]),
        ([Address], [IPv4/IPv6 integer components. Invalid components classify Reserved. Policy uses Public, Loopback, Private or Reserved.], [Resolver observes; destination policy decides]),
        ([Failure], [Opaque reason, submission evidence, optional final status and retained response headers. Kind is closed; detailed reason/cause unions may grow.], [Boundary that detects failure]),
        ([Deadline and token], [Opaque VM-local monotonic instant; shared latched cancellation capability. Neither is durable or part of cassette matching.], [Caller owns scope]),
        ([Script and cassette], [Ordered request/reply values with bytes, heads, trailers or typed terminal failure. A script's finite estimated data budget differs from file bytes.], [Caller or file decoder supplies]),
        ([Request id and correlation], [Fresh UUID v4 invocation identity and independently supplied caller correlation. Neither grants retry permission.], [HTTP Gun derives id; caller supplies correlation]),
      ))
      #points(
        [Authority is held by process destinations and opaque capabilities. Names identify a supervised client's current incarnation. They are not credentials or durable exchange identifiers.],
        [Commands include startup, open, read, close, stop, reserve capture, write observation, finish and abort. HTTP heads/bytes/trailers, connection capacity/down signals and local timers are observed events. Observation milestones are best-effort notifications rather than an event-sourced history.],
        [The model census covers four stateful authorities and nine value families. There is no application business entity or remote execution ledger. Local request references index pending work and do not survive restart.],
      )
    ])

    #subsection(title: "Client and connection authorities", [
      #state-type(id: "client-phase", title: "Client phase", variants: ("running", "draining", "closed"))
      #entity(id: "client", title: "Client pool", description: [The aggregate owning one client's capacity, admission and lifetime.], kind: "aggregate", owner: "HTTP exchange", lifecycle: "stateful", domain: "HTTP exchange", tint: "teal")[
        #attribute(id: "phase", name: "Phase", type: "Client phase", provenance: "derived", state-type: "client-phase", state-machine: "client-lifetime")[Established by startup and stop transitions; derived at mutation.]
        #attribute(name: "Configuration", type: "Validated client policy", provenance: "authored")[Immutable startup limits, trust, protocol, destination, redaction and observation choices.]
        #attribute(name: "Capacity membership", type: "Connections, owners and origin queue", provenance: "derived")[Current owned resources and pending work; updated together at admission and release.]
        #relates(cardinality: "1 : 0..n")[owns connection reservations]
        #relates(cardinality: "1 : 0..n")[tracks body owners until close or process death]
      ]
      #state-machine(id: "client-lifetime", subject: "client", state-field: "phase", state-type: "client-phase", title: "Client draining", caption: [Closed includes an absent process. A named handle reaches a replacement pool without reviving old exchanges.], states: ("running", "draining", "closed"), initial: "running", accepting: ("closed",), transitions: (("running", "draining", "stop"), ("draining", "closed", "active leases settle or grace expires"), ("running", "closed", "process loss")))
      #state-type(id: "connection-phase", title: "Connection phase", variants: ("resolving", "connecting", "settling", "ready", "checking", "checked", "going-away", "removed"))
      #entity(id: "connection", title: "Connection reservation", description: [A pool-owned identity for preparation and a native connection's capacity.], kind: "entity", owner: "HTTP exchange", lifecycle: "stateful", domain: "HTTP exchange", tint: "teal")[
        #attribute(id: "phase", name: "Phase", type: "Connection phase", provenance: "derived", state-type: "connection-phase", state-machine: "connection-lifetime")[A transition-derived scheduling state; removed means absent from the pool.]
        #attribute(name: "Origin", type: "Canonical origin", provenance: "derived")[Derived from the first request without changing original HTTP authority.]
        #attribute(name: "Checked answer", type: "Complete admitted address set", provenance: "observed")[The resolver's answer checked before opening; retained for every reuse-policy intersection.]
        #attribute(name: "Used capacity", type: "Active leases", provenance: "derived")[One for H1; concurrent stream count bounded by local and peer capacity for H2.]
        #relates(cardinality: "n : 1")[belongs to one client pool]
        #relates(cardinality: "1 : 0..n")[carries stream leases]
      ]
      #state-machine(id: "connection-lifetime", subject: "connection", state-field: "phase", state-type: "connection-phase", title: "Connection preparation and reuse", caption: [Settling applies to H2; Checking and Checked apply to H1. A checked observation is consumed by one admission pass.], states: ("resolving", "connecting", "settling", "ready", "checking", "checked", "going-away", "removed"), initial: "resolving", accepting: ("removed",), flow: "top-to-bottom", transitions: (("resolving", "connecting", "whole answer admitted"), ("resolving", "removed", "refusal / expiry / no waiter"), ("connecting", "settling", "H2 up"), ("settling", "ready", "initial SETTINGS"), ("settling", "removed", "down / idle"), ("connecting", "checked", "H1 up"), ("ready", "checking", "H1 reuse candidate"), ("checking", "checked", "connected H1 observed"), ("checking", "removed", "unusable / job loss"), ("checked", "ready", "launch or admission pass ends"), ("connecting", "removed", "connect failure"), ("ready", "removed", "down / idle / dirty H1 release"), ("checked", "removed", "shutdown / loss"), ("ready", "going-away", "stream refused as peer draining"), ("going-away", "removed", "last lease released / down")))
      #points(
        [A vacant client/connection is represented by process absence or removed membership. Restart creates new authority. Checked readiness can be revoked by job failure or discarded at the end of an admission pass.],
        [An H2 connection that is up but has not received the peer's initial SETTINGS is settling: it carries no stream and counts as a preparation. SETTINGS make it Ready with protocol and capacity; a peer that later advertises zero capacity leaves it Ready and full, no longer preparing. Existing used streams may exceed a newly reduced peer limit; the pool admits no additional stream until usage falls below it.],
      )
    ])

    #subsection(title: "Body and capture authorities", [
      #state-type(id: "body-phase", title: "Body phase", variants: ("opening", "reading", "finished", "rejected", "closed"))
      #entity(id: "body", title: "Body owner", description: [The aggregate serializing one request attempt and response cursor.], kind: "aggregate", owner: "HTTP exchange", lifecycle: "stateful", domain: "HTTP exchange", tint: "teal")[
        #attribute(id: "phase", name: "Phase", type: "Body phase", provenance: "derived", state-type: "body-phase", state-machine: "body-lifetime")[Finished retains success or failure; Rejected retains an opening failure. Closed means actor absence.]
        #attribute(name: "Opening process", type: "Read authority", provenance: "observed")[The caller identity fixed at admission; monitored for its complete lifetime.]
        #attribute(name: "Head and terminal outcome", type: "Observed HTTP facts", provenance: "observed")[Admitted final status and head plus eventual trailers or typed failure.]
        #attribute(name: "Demand and retained bytes", type: "One read wait and bounded byte queue", provenance: "derived")[Current cursor, queue bytes and flow credit; updated by reads and delivered events.]
        #relates(cardinality: "n : 1")[is tracked by one client pool]
        #relates(cardinality: "1 : 0..1")[holds one stream lease]
        #relates(cardinality: "1 : 0..1")[feeds one capture reservation]
      ]
      #state-machine(id: "body-lifetime", subject: "body", state-field: "phase", state-type: "body-phase", title: "Body lifetime and terminal retention", caption: [Reading failures settle in Finished with an error. Closing settles unfinished HTTP and stops the actor; copying a capability never transfers ownership.], states: ("opening", "reading", "finished", "rejected", "closed"), initial: "opening", accepting: ("closed",), transitions: (("opening", "reading", "final head admitted"), ("opening", "rejected", "opening failure"), ("reading", "finished", "EOF / failure / expiry"), ("opening", "closed", "close / owner loss"), ("reading", "closed", "close / owner loss"), ("finished", "closed", "close / owner loss / client loss"), ("rejected", "closed", "opener completes cleanup")))
      #state-type(id: "recording-phase", title: "Recording phase", variants: ("active", "closing", "sealing", "sealed", "broken"))
      #entity(id: "recording", title: "Recording session", description: [The aggregate owning exchange order, writer acknowledgment and publication.], kind: "aggregate", owner: "HTTP exchange", lifecycle: "stateful", domain: "HTTP exchange", tint: "teal")[
        #attribute(id: "phase", name: "Phase", type: "Recording phase", provenance: "derived", state-type: "recording-phase", state-machine: "recording-lifetime")[Finalization transitions derive from reservations, jobs and publication acknowledgment.]
        #attribute(name: "Exchange positions", type: "Ordered capture reservations", provenance: "derived")[Monotonic zero-based positions assigned at reservation, not at HTTP completion.]
        #attribute(name: "Storage budget", type: "Stored bytes plus held bodies", provenance: "derived")[Conservatively charged before enqueueing fragments or retaining whole-body redaction input.]
        #attribute(name: "Publication choice", type: "Destination and replacement policy", provenance: "authored")[Explicitly chosen at record startup; destination is not part of safe error detail.]
        #relates(cardinality: "1 : 0..n")[owns capture reservations]
        #relates(cardinality: "1 : 0..1")[owns a current writer and a finish waiter]
      ]
      #state-machine(id: "recording-lifetime", subject: "recording", state-field: "phase", state-type: "recording-phase", title: "Recording finalization", caption: [A waiting caller may leave Closing or Sealing without aborting capture. Atomic publication remains the irreversible commit point.], states: ("active", "closing", "sealing", "sealed", "broken"), initial: "active", accepting: ("sealed", "broken"), transitions: (("active", "closing", "finish accepts one waiter"), ("closing", "sealing", "all reservations and writes terminal"), ("sealing", "sealed", "publication job acknowledged"), ("active", "broken", "capture failure / abort"), ("closing", "broken", "failure / abort / owner loss"), ("sealing", "broken", "publication failure / abort race")))
      #points(
        [Capture stream state is AwaitHead, Receiving, Buffering or Ended. Receiving retains chunk framing; Buffering retains the whole body for redaction. Head starts Receiving or Buffering; bytes advance that state; completion/failure ends it. Invalid observation order breaks the recording.],
        [Read wait presence, capture acknowledgment presence and HTTP phase are independent state axes. At most one read wait and one outstanding capture acknowledgment exist per body. A terminal HTTP result cannot become unsuccessful solely because its consumption occurs after the deadline.],
      )
    ])
  ])

  #section(title: "Client configuration and lifecycle", lead: "Pure setup, shared views and explicit resource lifetime.", body: [
    #contract(name: "Client configuration boundary", mission: [Validate complete settings before resources start.], answers: answers-data(
      responsibility: [Own defaults, pure setters and startup validation.],
      interface: [`config.default`, `with_*`, `validate`; `start` or `supervised(config, name)`.],
      interactions: [The validated settings feed pool, body owners, destination preparation and recorder startup.],
      invariants: [A setter starts no process. Invalid settings cannot produce a live pool.],
      failure: [InvalidConfig retains ConfigError; startup failure is StartFailed.],
    ))
    #subsection(title: "Configuration validation and mode choice", [
      #points(
        [`Config`, `Policy`, `Redaction` and `RecordOptions` are opaque caller-built values. Value-first setters permit extension without forcing callers to construct all fields. Returned Buffered and Stats records are read by label; consumers leave room for added fields. #adr(2)],
        [Positive capacities are required for connections, per-origin connections, H2 streams, open bodies, header bytes/count, buffered bytes and batch bytes. Queue, request-body and response-body limits may be zero. Connect, pool, idle and pooled-idle timeouts are positive; shutdown may be zero. Every configured timeout is at most 2#super[32] − 1 ms, about 49 days, the longest wait `receive` accepts. The idle timeout may instead be explicit Infinity. The request timeout is not configuration: it belongs to each call.],
        [In-memory trust anchors must be nonempty whole-byte values and their list must be nonempty. Invalid host-list entries fail configuration validation. Actual certificate or CA-file validity is established by OTP when connecting, rather than by pure settings construction.],
        [Live startup, offline startup and recording startup return the same Client type. Recording also returns a Recording capability. Application startup chooses a mode explicitly; requests read no environment variables and contain no automatic mode fallback.],
      )
      #behavior(title: "Invalid startup has no usable client", level: "boundary", area: "Client configuration")[
        #given[the complete client settings are invalid]
        #when[the caller starts that client]
        #then[startup returns the typed configuration failure]
        #then[no usable client capability is returned]
      ]
    ])
    #subsection(title: "Default settings", [
      #points(
        [Every timeout, deadline and wait is a `gleam/time/duration.Duration` held as whole milliseconds; a sub-millisecond remainder rounds away from zero. An unbounded idle timeout is `config.Infinity`; a bounded one is `config.After(duration)`. Every request has a finite deadline, and each request phase is also capped by the time left in the request.],
        [`config.validate` checks settings without starting a process. `start` returns InvalidConfig for an out-of-range value. Capacity and timeout defaults appear in Budgets and effect timing.],
      )
      #facts(([Setting], [Default], [Selected with]), (
        ([Destinations], [Public addresses only], [`config.allow_loopback`, `config.with_destination`]),
        ([Plaintext `http://`], [AllowPlaintext], [`destination.with_plaintext`]),
        ([Destination per view], [Not required], [`config.require_view_destination`]),
        ([TLS client identity], [None], [`config.with_client_identity`]),
        ([Protocol and server trust], [HTTP/1.1; system CAs; peer and host name verified], [`config.with_protocol`, `config.with_trust`]),
        ([TLS cipher suites], [OTP defaults], [`config.with_cipher_suites`]),
        ([Cassette redaction], [Credential headers `authorization`, `proxy-authorization`, `cookie`, `set-cookie`, `x-api-key`, `api-key`, `x-goog-api-key`, `x-auth-token`, `x-access-token`, `x-amz-security-token`, `x-csrf-token`; credential query parameters; credential fields in form and JSON bodies], [`config.with_redaction`]),
        ([Observations], [`sinal.emit`, following the application's routes], [`config.with_observations`, `config.without_observations`]),
        ([Client label in events], [None], [`config.with_label`]),
      ))
    ])
    #subsection(title: "Client certificate identity", [
      #points(
        [`client_identity.from_pem` admits a nonempty leaf-first PEM certificate chain and exactly one unencrypted PEM private key into an opaque immutable #term("term-client-identity") snapshot. It performs no filesystem or network operation. Malformed certificate/key input and encrypted private keys produce typed errors without retaining the input in diagnostics. OTP owns PEM/DER parsing and TLS algorithm support; the client chooses only between OTP's default cipher suites and those plus TLS 1.2 ECDHE AES-CBC suites. #adr(11)],
        [`client_identity.from_signer` admits the same certificate chain with a `Signer` in place of a key: the application keeps the private key and signs what the handshake asks it to sign. `RsaSigner` receives a typed `RsaRequest`, the whole message with a SHA-2 hash and either RSA PKCS#1 v1.5 or RSA-PSS carrying OTP's salt length and MGF1 hash; `Signer` may gain variants for other key kinds. The identity holds the chain and the function, never key material. Admission checks neither the key kind nor certificate/key pairing, as for PEM identities. #adr(20)],
        [The signer runs in the connection's OTP ssl process once per full handshake that requests a client certificate: each new connection's opening handshake and each server-initiated TLS 1.2 renegotiation. Requests on an open connection and resumed TLS 1.2 sessions never sign. OTP stores a TLS 1.2 session under the TLS server name and looks it up by the connected address; HTTP Gun always connects to a checked address and sends the server name for a named host, so only IP-literal origins resume. OTP's session cache is VM-wide, so a client with the same chain can resume a session another client's signer authenticated. OTP offers no TLS 1.3 resumption by default. The connect timeout bounds the opening handshake without interrupting the signer, so applications bound signer work themselves. The signer shares the ssl process's mailbox and must leave no message in it; ssl logs unexpected messages with their content.],
        [A refusal is `Error(Nil)`, a panic, a result that is not whole bytes, or a request outside the closed types, which is refused before the signer is called. The adapter discards the exception and raises a fixed reason, which OTP turns into a locally generated `handshake_failure` alert. That native term equals the one a server-sent alert produces, so the adapter also sets a per-connection atomic flag. The Gun event handler carries the flag only until the opening handshake succeeds and reads it at termination: a failed opening handshake is `ConnectionFailed(ClientSigningFailed)` with NotSent, and once the opening handshake has succeeded the flag no longer relabels a termination reason. A refusal during renegotiation comes after submission and OTP closes the socket without notifying its owner, so that request ends only at its own deadline or idle timeout, MaybeSent. HTTP Gun never logs, stores or returns a signing request, a signature or a signer exception.],
        [`config.with_client_identity` selects that snapshot for the client's TLS connections. Identity omission preserves ordinary server-authenticated TLS. Server trust and HTTPS hostname verification remain independent of client authentication. Plaintext connections never transmit certificate/key material.],
        [Each client has its own pool and one immutable identity. The client pool plus canonical origin partitions authenticated connections. Views share that identity and cannot replace it. Every reconnect uses the same admitted bytes; replacing an application file cannot change an existing client's identity.],
        [Rotation starts a new client with a newly admitted identity, directs new application work to that client, and stops the old client under its existing drain contract. In-flight old-client work uses its old authenticated connection until completion or drain expiry. Applications that need old results await and consume them before stop; shutdown grace covers active HTTP leases, and pool exit ends retained body access. Applications own overlap capacity and credential acquisition; HTTP Gun owns no file watcher or credential registry.],
        [PEM admission establishes decoding, not certificate trust, expiry, permitted usage or certificate/key pairing. TLS establishes those connection properties. TLS refusals retain existing typed transport causes and submission evidence. TLS 1.3 can reject authentication after the client considers its handshake complete, so a refusal can be MaybeSent after the Gun request call. No request is replayed.],
        [Identity material remains only in caller-owned input/configuration and the native TLS state that needs it. HTTP Gun error descriptions, observations and cassettes contain no configured certificate or private key. Opaque values are not encrypted memory; callers must not print arbitrary configuration/runtime state.],
      )
      #behavior(title: "TLS presents only the configured client identity", level: "boundary", area: "Client identity")[
        #given[a server requires a trusted client certificate]
        #when[a configured client performs a secure request]
        #then[the server observes that client's admitted certificate and returns its ordinary response]
        #then[missing or rejected identity produces a typed failure without automatic retry]
      ]
      #behavior(title: "An application signer authenticates without key material", level: "boundary", area: "Client identity")[
        #given[a server requires a trusted client certificate and an application process holds the private key]
        #when[a client with a signer identity opens a TLS 1.2 or TLS 1.3 connection]
        #then[the signer receives one typed request in a scheme the server accepts, and the server observes the admitted certificate]
        #then[later requests on that connection and a resumed session call no signer; a server-initiated renegotiation calls it again]
        #then[a signer refusal fails the opening request with ClientSigningFailed and NotSent, of kind Refused and not retryable, which a server refusal never yields]
      ]
      #behavior(title: "Rotation preserves in-flight identity", level: "boundary", area: "Client identity")[
        #given[an old client has an active exchange and a new client has a different identity]
        #when[application work switches to the new client and the old client drains]
        #then[new-client requests authenticate with the new identity on separate connections]
        #then[the active old-client exchange retains its old identity until completion or drain expiry]
        #then[reconnection by an unstopped client retains its original identity snapshot]
      ]
    ])
    #subsection(title: "View composition and time authority", [
      #points(
        [A #term("term-client-view") copies only a handle and its view values. A bound added to a view never removes one it already has: the earliest deadline ends the request, any token cancels it, the smallest body limit applies, and destination setters append policies whose intersection is the #term("term-destination-policy") applied at every operation. So an application's bounds hold in every library it passes the view to. The timeout, the idle timeout and the correlation are single values; the latest call replaces them. #adr(30)],
        [`with_cancellation` retains the view's tokens and adds a distinct token. Any retained token can cancel requests through that view without cancelling another token or changing another view.],
        [`cancellation.with_token` creates one #term("term-cancellation-token") process for its lexical scope. Cancellation kills the token process, which makes every copy remain cancelled. Current pending and body owners receive their monitors' death signal; a later attempt sees the dead token before submission. Pending rejection, admission handoff and body termination remove every owned token monitor. Adding cancellation creates no process and takes no token lifetime ownership. #adr(12) records the library-composition requirement. Callback return, exception or creator death ends the token. Applications bound the number and lifetime of token scopes.],
        [Every request has a finite deadline, fixed by the calling process at the invocation's monotonic entry instant before admission: the earliest absolute deadline set on the view, the view's relative timeout from entry, the earlier of the two when both are set, or 30 seconds from entry when neither is. A timeout of zero or less fails before admission with NotSent, and its reason follows the same rule as any other timeout. #adr(21) The deadline carries its reason through the pool and the body owner to the caller: DeadlineExceeded when an absolute deadline ends the request, or ends it together with the timeout, and RequestTimeout when a relative timeout does. #adr(31)],
        [The calling process enforces the deadline. It waits for the pool and then the body owner until the deadline plus a short grace, and on expiry returns the reason of the deadline with MaybeSent, because the process holding the reply may have submitted the request. Body reads and closes wait until the later of the deadline and the call, plus the same grace. Replies reach the caller through a per-call alias that the caller deactivates when its wait ends, so no reply of an abandoned call stays in its mailbox.],
        [The absolute Deadline is VM-local and cannot be serialized as durable policy. Reading remaining duration never renews it. Every public duration is converted to whole milliseconds with sub-millisecond remainders rounded away from zero. Nonpositive Deadline creation is immediately expired.],
        [Views do not change immutable client identity, connection trust, protocol, resolver or startup socket timeout options. Idle read can be replaced per view; pooled socket send settings continue to use startup idle timeout. The body owner's independent overall timer still cancels an earlier request budget. A view's timeout, deadline and idle timeout, a read's wait and a recording's wait have no maximum, because their setters cannot refuse a value: callers wait in steps, and a timer for an absolute time is set for a century at most.],
        [`with_body_limit` bounds each response body through the view, however it is read. Of several limits the smallest applies, so a library never lifts its caller's limit. A negative limit fails before submission. A zero limit permits only an empty body. Without a view limit `send` and `batch` collect up to a fixed limit that no setting changes, and a stream has no size limit. #adr(29) #adr(30)],
      )
      #behavior(title: "Independent cancellation authorities remain effective", level: "boundary", area: "Client views")[
      #given[a client view retains application cancellation and additional operation cancellation]
      #when[either cancellation is requested]
      #then[unfinished requests through that view terminate with cancellation and their existing submission evidence]
      #then[a later attempt through that view fails before submission]
      #then[the other cancellation authority and other client views remain unchanged]
      #then[the request removes all cancellation monitors when its ownership ends]
      ]
    ])
    #subsection(title: "Supervision shutdown and mailbox lifetime", [
      #points(
        [`start` links the pool to its caller. `supervised(config, name)` supplies a child specification; `named(name)` is pure and targets the current registered process. During restart absence, operations return ClientClosed with NotSent. An old body is never revived by pool restart.],
        [`stop` refuses new admission, fails queued work with ClientClosed/NotSent and waits for active leases within the #term("term-shutdown-grace"). Grace expiry locally closes unfinished bodies and native connections. Completed retained body actors lose the client authority when the pool exits. Repeated stop is harmless.],
        [Shutdown grace bounds the planned drain. Serial body close calls, actor scheduling and synchronous observation handlers are additional work; this is not a hard real-time stop bound.],
        [Pool notifications go to the pool actor. Gun replies go directly to the body owner. Public calls monitor only their own target, consume the typed result and flush that monitor on completion. An open call waits on two targets in turn: the pool until admission, then also the body owner, which announces itself to the caller before it can answer. A body owner that exits before answering yields RequestFailed(UnknownTransport) with MaybeSent, and one that stays alive without answering is bounded by the caller's deadline, so no fault in the process holding the reply leaves the caller waiting. Response data and stale monitor notifications are not forwarded to the HTTP caller.],
      )
      #behavior(title: "Stop ends admission before draining", level: "boundary", area: "Client lifecycle")[
        #given[the client has pending and active work]
        #when[the caller stops it]
        #then[new and waiting attempts fail before submission]
        #then[active exchanges may finish within the drain period]
        #then[remaining exchanges are locally closed when draining ends]
      ]
    ])
  ])

  #section(title: "Admission and destination policy", lead: "Refuse invalid or unauthorized attempts before submission.", body: [
    #subsection(title: "Request admission order", [
      #points(
        [The invocation entry instant is captured before caller-side validation. Already cancelled tokens, expired absolute deadlines and negative body limits fail early. Body bit size must be divisible by eight. The method and lowercase header names must be tokens. Origin/port and target reject invalid forms.],
        [Paths start with a slash. Host, path and query reject space, CR, LF, TAB and NUL, compared by code point. Header values reject CR/LF/NUL and delivered request headers also pass the shared token/control/size check. Limits count name plus value bytes rather than wire delimiters.],
        [The pool checks required view destination and request body/header limits, then reserves capture when appropriate. Deadline, monitors and timers belong to the pending entry before leasing. A new request never overtakes an existing request in its origin lane.],
        [The #term("term-origin") is cached after validation. Pending entries, owner indexes, cancellation indexes, FIFO links and waiting count mutate together. Removing expired/dead work unlinks it immediately, including work behind a blocked origin head.],
        [Connecting reservations are distinct from waiting queue entries. A request starting a connection may wait for its connect timer beyond ordinary checkout expiry, while its overall deadline still caps the attempt. Resolving and connecting reservations consume connection capacity.],
      )
      #behavior(title: "A full queue refuses before submission", level: "boundary", area: "Request admission")[
        #given[no eligible lease is available and waiting admission is full]
        #when[another request seeks admission]
        #then[the request fails with capacity refusal and NotSent]
        #then[existing waiting requests preserve admission order]
      ]
    ])
    #subsection(title: "Address classes and policy intersection", [
      #points(
        [Public-only is the default. Loopback and private networks require explicit opt-in. Reserved addresses remain refused under every option. Host lists restrict the original case-insensitive host and optional port; they do not authorize TLS downgrade, DNS aliases, paths or application access.],
      )
      #facts(([Class], [Address classification], [Admission]), (
        ([Loopback], [127/8 and IPv6 loopback], [Explicit client/view permission]),
        ([Private], [RFC1918, carrier-grade 100.64/10 and IPv6 ULA], [Explicit private permission]),
        ([Reserved], [Invalid components; unspecified, link-local, multicast/broadcast; documentation/benchmark ranges; 192.0.0/24; 192.88.99/24; 6to4, Teredo, ORCHID, 100::/64, 3fff::/20; remaining special IPv6 outside public global unicast], [Always refused]),
        ([Metadata exceptions], [100.100.100.200 and fd00:ec2::254], [Reserved even with private permission]),
        ([Embedded IPv4], [IPv4-mapped IPv6 and 64:ff9b::/96], [Inherit embedded IPv4 class]),
        ([Public], [Other admitted IPv4 and remaining 2000::/3 IPv6 global unicast], [Default permitted]),
      ))
      #points(
        [A host list entry is host, host:port, bracketed IPv6 or bracketed IPv6:port. An empty list admits no host. Whitespace, URI delimiters, empty names and invalid ports fail validation. `destination.check` checks literal addresses and the host list without resolving hostname answers.],
        [Plaintext is AllowPlaintext, PlaintextToLoopbackOnly or RequireTls. A loopback-only plaintext choice checks every address in the complete answer, including reuse. HTTPS remains subject to address policy and verified TLS.],
        [A client shared by tenants with different destinations must admit the union of their destinations. A call that holds the client without a tenant view reaches that union, so `require_view_destination` makes the client policy only bound what a view may narrow to. A view that admits more than the client receives only what both admit.],
        [Every startup policy and appended view policy must admit the original host/port and every resolved address. No view can widen the client. For `require_view_destination`, one policy must have a host list or refuse an address class admitted by the client. A scheme-only restriction never satisfies it. The required-view check also runs offline. #adr(4)],
      )
      #behavior(title: "A view must select its own destination", level: "boundary", area: "Destination policy")[
        #given[the client requires a view destination]
        #given[the view only tightens the plaintext rule]
        #when[the caller opens a request through that view]
        #then[the request is refused with ViewDestinationRequired and NotSent]
        #then[no address resolution or request submission begins]
      ]
    ])
    #subsection(title: "Resolution TLS and worker ownership", [
      #points(
        [Each new hostname connection obtains A and AAAA answers once, sequentially within one connect budget. A family with no records contributes an empty list. A lookup failure fails closed even when the other family succeeded. A fully empty answer fails.],
        [The #term("term-checked-answer") includes every returned address. The first admitted address is the selected IP tuple. There is no alternate-address retry, Gun DNS fallback or HTTP Gun cross-connection DNS cache. OTP may apply its own resolver cache.],
        [Original host authority and TLS server identity remain distinct from the selected IP tuple. TLS uses peer verification and HTTPS hostname matching. IP literals omit the SNI option entirely; they never use SNI disable. System trust, PEM CA file and DER anchor list replace one another. A caller Host header changes no resolution/TLS authorization.],
        [A client offers OTP's default cipher suites. `OtpDefaultsAndTls12Cbc` appends the TLS 1.2 suites with ECDHE key exchange, AES-CBC encryption and an HMAC-SHA-256 or HMAC-SHA-384 MAC after them, for servers that accept only those. It is a client setting that views cannot change, it leaves verification, trust and destination policy unchanged, and every choice is valid. No other cipher, version or verification option is exposed. #adr(17)],
        [Each resolving reservation has one Gleam guardian and one linked worker bounded by connection capacity. Pool death or job deadline kills the worker. Request cancellation/owner death removes unused reservations; late answers cannot reopen removed membership. Other origin lanes can progress while a callback blocks.],
        [Custom resolvers are trusted callbacks supplied complete host/budget input. They own resources they spawn and their memory allocations. Killing the worker does not claim cleanup of independently spawned callback resources.],
      )
      #behavior(title: "Mixed address answers fail closed", level: "boundary", area: "Address admission")[
        #given[one resolved address violates an applicable destination policy]
        #when[the complete answer is considered for a new connection]
        #then[the entire attempt is refused before submission]
        #then[an allowed address in that answer is not used as a fallback]
      ]
    ])
  ])

  #section(title: "Connection pool and leases", lead: "Reuse eligible capacity with explicit preparation and release.", body: [
    #contract(name: "Pool lease boundary", mission: [Own finite transport and retained-body admission.], answers: answers-data(
      responsibility: [Serialize queue membership, preparation reservations, connection usage and owner membership.],
      interface: [A validated invocation receives one body owner or a NotSent refusal. Stats expose connections, open bodies and queued requests.],
      interactions: [DNS/H1 jobs report to this incarnation; body owners release leases and report closure separately.],
      invariants: [One H1 lease per connection; H2 usage respects observed and local capacity; retained handles consume finite admission.],
      failure: [Connection loss removes membership; admitted bodies receive their own conservative failure.],
    ))
    #subsection(title: "FIFO lanes and bounded preparation", [
      #points(
        [Live/recording scheduling uses one FIFO #term("term-origin-lane") per canonical origin. An admission pass stops at a blocked lane head and considers other lanes. Lanes that make progress rotate their position. Playback uses one global session lane to preserve matching order.],
        [Reuse comes before opening another connection. If global capacity is full, an unused ready connection for another origin may be evicted when that origin has no waiter. Idle sockets are a cache rather than a permanent capacity claim. #adr(3)],
        [Resolving/connecting/checking slots are finite. An origin prepares at most one new connection per waiting request, within its per-origin and the total connection limits. Behind a waiting lane head, requests without a preparation start one, oldest first, but never launch: the head takes the first connection that becomes ready. A preparation's own connect budget bounds its connection; no waiting request's deadline shortens it or discards it, and each request's deadline is checked when it takes a lease. At most one H1 readiness job exists per connection. A readiness job also reserves an open body slot to preserve admission order at capacity one. #adr(22)],
        [Work crossing process boundaries captures only required values. A batch worker captures one input and its operation. Release/capture callbacks capture message destinations. They do not capture pool pending queues or completed batch results.],
      )
    ])
    #subsection(title: "H1 readiness and H2 capacity", [
      #points(
        [An H1 lease is exclusive; the package does not pipeline independent requests. Before idle reuse, a bounded Gleam job calls supported `gun:info` and accepts connected HTTP state. Checking never blocks the pool. Checked is valid for one immediate admission pass and is reset if a body cannot launch.],
        [An unusable idle H1 connection is discarded before Gun request invocation. The original request retains position, deadline and cancellation while replacement preparation proceeds. A peer may still close after inspection; that submitted failure remains MaybeSent without retry.],
        [Http1 selects H1. PreferHttp2 negotiates H2 over TLS with H1 fallback; plaintext uses H1. RequireHttp2 refuses H1 negotiation and supports plaintext H2 prior knowledge. HTTP/2 receives no application stream before initial peer SETTINGS. Capacity is the lower of peer and configured stream limits.],
        [Gun owns H2 flow control, framing, GOAWAY and stream state. The pool uses supported up/settings/down events. Eligibility inspection is not atomic with GOAWAY or request submission. A race returns conservative failure and performs no hidden replay. Gun reports no GOAWAY event, so the pool learns that a connection is going away from the first body owner whose stream Gun refuses as PeerDraining. From then the connection admits no stream, keeps the streams it carries and is closed when the last of them is released. #adr(8)],
        [An unexpected body-owner initialization failure may lack a stream reference; the pool closes that connection and affected siblings can fail. Healthy H2 sibling preservation applies to ordinary stream cancellation, not to lost connection ownership.],
      )
    ])
    #subsection(title: "Lease release and retained handles", [
      #points(
        [#term("term-http-termination") releases the #term("term-stream-lease") exactly once. The #term("term-open-body-slot") remains occupied for a finished explicit handle until close or process death. Stats therefore distinguish finished handles from used transport streams.],
        [Clean H1 completion allows reuse unless request or response contains a case-insensitive comma-separated Connection close token. Early H1 cancel/failure retires the exclusive connection. H2 cancellation cancels that stream and preserves healthy siblings.],
        [Retained bytes/trailers and terminal failure are readable after HTTP completion, even if the deadline subsequently passes. Closing clears cursor authority and is idempotent. Owner death and client loss converge on the same local cleanup.],
        [Gun's own closing timer never ends a call: a call ends at its deadline, its idle bound, its cancellation, its body close, the end of the response, a transport failure or the loss of its client. The closing timer is disabled for H1 and H2, so a response that announces `connection: close` or arrives after GOAWAY streams until it ends or its call ends. A connection never outlives its client: a body owner that loses its client closes its connection. #adr(24)],
        [A ready unused connection gets one generation-marked idle timer. Reuse invalidates its old idle reference. Stale timers cannot close an in-use connection.],
      )
      #behavior(title: "Closing one H2 body preserves siblings", level: "boundary", area: "Connection leases")[
        #given[healthy independent exchanges share an H2 connection]
        #when[one owner closes its unfinished body]
        #then[that exchange settles as local cancellation]
        #then[healthy sibling exchanges remain usable]
      ]
    ])
  ])

  #section(title: "Body demand and response fidelity", lead: "One cursor consumes generic bytes without a forwarding reader.", body: [
    #subsection(title: "Head admission and wire boundaries", [
      #points(
        [`open` returns only after final response headers pass admission. Informational heads are checked then discarded. Final status, duplicate ordered headers, bytes and trailers are preserved. Gun applies HTTP empty-body/framing rules. Protocol upgrades fail as unsupported request outcomes.],
        [The shared delivered-header check counts every pair and every name/value byte, including the final pair. Names are tokens; values reject controls except HTAB. Informational, final and trailer lists each pass it independently. There is no cumulative informational-response count limit beyond the request/idle budgets.],
        [Gun receives the configured ordinary-header count for H1 and one extra H2 allowance for the status pseudo-header. HeaderLimitReached represents a dependency rejection without a measured value. LimitExceeded is reserved for measurements HTTP Gun actually made.],
        [Admission occurs after Gun/Cowlib parsing. It does not bound raw status lines, whitespace/delimiters, TLS buffers, HPACK expansion or parser allocations. Gun discards reason phrases, including experimentally accepted control/mixed-terminator forms. HTTP Gun cannot reject discarded data through this event API. #adr(8)],
        [Invalid status/framing can surface as dependency crash or PeerClosed without precise raw-wire diagnosis. Close-delimited TLS EOF without close_notify can be indistinguishable from truncation. Consumers needing proof of completeness require declared HTTP framing and payload validation.],
      )
    ])
    #subsection(title: "Demand reads and terminal arbitration", [
      #points(
        [The opener is the sole read owner. If a #term("term-read-wait") already exists, a read from another process returns ReadConflict before owner validation. Otherwise another process returns WrongOwner. A read from the opener replaces a read wait it left behind, because the opener waits for one read at a time. Another capability holder may close the shared body. #adr(25)],
        [`next` waits for Chunk, End(trailers) or Failure. `next_within` adds a local wait; expiry returns None and removes only that read wait. The reading process enforces the local wait too, so an owner that cannot answer holds it no longer than the local wait plus the grace. Already admitted bytes and outstanding credit remain. A polling read still grants demand before local expiry is honored.],
        [Each read carries how many chunks the reader has received. The owner keeps the last chunk it sent until a later read shows it arrived, and sends it again to a read whose count shows it did not, so a read the reader gave up loses no chunk. #adr(25)],
        [The owner maintains one outstanding #term("term-flow-credit"). A reader drains admitted queued bytes before requesting more data. There is no actor that eagerly reads and forwards chunks into another unbounded mailbox.],
        [Every delivered data event decrements credit and undergoes buffered-byte admission before retention. A single chunk must fit. Message credit and supported H2 receive windows do not establish a byte-allocation bound inside Gun/Cowlib/OTP.],
        [Overall expiry, idle expiry, cancellation, close, owner/client death and native failure settle through the owner. Queued accepted bytes can be delivered before the terminal failure; a failed stream does not fabricate successful trailers. HTTP completion cancels its deadline timer unless capture is still pending.],
        [`with_response(client, req, on_failure, run)` maps opening failure to the caller's error type. Its callback returns Result and scope cleanup closes on success, failure or exception. Callback code owns read/application failure mapping; arbitrary callback computation is not interrupted by the HTTP timer after EOF.],
      )
      #behavior(title: "A local read wait preserves the stream", level: "boundary", area: "Response demand")[
        #given[an unfinished response has no available bytes]
        #when[the local read wait expires]
        #then[that read returns no event]
        #then[later reads continue on the same cursor]
      ]
      #behavior(title: "Completed HTTP survives later deadline passage", level: "boundary", area: "Response terminal state")[
        #given[a response has already completed with retained bytes and trailers]
        #when[the owner reads after its request deadline]
        #then[the completed response remains readable]
        #then[deadline passage does not replace completion with failure]
      ]
    ])
    #subsection(title: "Asynchronous application composition", [
      #points(
        [The async recipe uses a shared supervised client and an application-bounded job count. Each job's worker opens and reads its own body inside one cancellation scope. A monitor-only guardian kills the worker when its application owner dies. The recipe adds no library body server or task runtime.],
        [The sink runs synchronously before the next demand. It owns retained state, framing and semantic progress. EOF can precede sink completion; an HTTP deadline cannot interrupt arbitrary sink work. Application shutdown cancels then kills its own worker after finite grace if necessary.],
        [Job await timeout preserves the job. One creating process consumes one completion result. Job copies are not repeatable futures or ownership transfers. One job finishing never stops the shared HTTP client. The preserved executable recipe is `examples/async`.],
      )
    ])
  ])

  #section(title: "Budgets and effect timing", lead: "Independent capacities and clocks apply at named points.", body: [
    #facts(([Resource], [Default], [Admission or timing point]), (
      ([Connections], [16 total; 4 per origin], [Before resolution/Gun open; preparing reservations count]),
      ([H2 streams], [100 per connection], [Before submission; reduced by peer SETTINGS]),
      ([Open bodies / queued requests], [128 / 128], [Before owner creation / pending queue insertion; finished handles and H1 checking slots count]),
      ([Request body], [1 MiB], [Before admission; caller has already allocated bytes]),
      ([Headers], [16 KiB; 100 pairs], [Request validation; informational/final/trailer admission after parsing]),
      ([Buffered response], [128 KiB], [Before appending each delivered chunk]),
      ([Collected response], [8 MiB without a view limit], [While send/batch consume; body.collect takes its own limit]),
      ([Batch], [10,000 inputs; 1–1,024 workers; 64 MiB], [Before worker creation / shared charging before retaining collected chunks]),
      ([Script data], [16 MiB estimated], [Before playback actor startup; not measured VM memory]),
      ([Cassette read], [Caller max_bytes], [Read at most max_bytes + 1 raw bytes; parse checks encoded string length]),
      ([Recording], [16 MiB stored; 10,000 exchanges], [At start for the envelope, then before reservation/fragment enqueue, on the bytes the file holds; held redaction bodies charged]),
      ([Connect], [5 seconds], [One absolute budget from DNS start through TCP/TLS]),
      ([Pool wait], [5 seconds], [Admission to lease; new connection starter can use connect wait]),
      ([Request], [30 seconds or view replacement], [Invocation entry through response consumption; always finite, enforced by the caller with a short grace]),
      ([Idle read], [30 seconds or view replacement], [While opener waits for head or reader waits on empty queue; events reset activity]),
      ([Pooled idle / shutdown drain], [60 seconds / 5 seconds], [Ready unused connection / stop before forced local close]),
      ([Recording waiter], [One], [Wait timeout/death clears only the waiter; finalization continues]),
    ))
    #points(
      [The connect timer includes DNS, TCP and TLS. Native connect/handshake limits receive its remainder. DNS worker lifetime ends under the connection budget; pending request expiry discards unused preparation. Idle read is active only while demand is outstanding, rather than while application code holds a chunk.],
      [Native TCP/TLS send_timeout and send_timeout_close use startup idle timeout. Request-owner expiry independently bounds fresh and reused buffered uploads. H1 expiry closes its exclusive connection; H2 stream cancellation preserves healthy siblings. No idle bound is claimed when the idle timeout is Infinity.],
    )
    #facts(([Boundary], [Effect committed or observed], [Failure and uncertainty]), (
      ([Validated invocation], [No network action], [Invalid/refused/capacity failure has NotSent]),
      ([Resolution admitted], [Address set authorized; no HTTP submission], [Connecting failure remains NotSent]),
      ([Gun request invoked], [One asynchronous transport request issued], [Every later live failure is MaybeSent, except Gun's refusal on a closing connection, which is NotSent; the return does not establish whether a socket write or remote receipt occurred]),
      ([Final head admitted], [Status and headers observed], [Streaming caller owns head; collection failures retain redacted headers/status]),
      ([HTTP EOF], [Transport lease may release], [Application consumption and capture finalization may remain incomplete]),
      ([Capture acknowledgment], [Writer fragment and close completed], [No fsync or power-loss persistence established]),
      ([Atomic link/rename], [Completed cassette visible at destination], [Abort cannot undo commit; a racing interruption can leave visible publication despite uncertain finish acknowledgment]),
      ([Observation delivery], [Best-effort notification], [No HTTP/capture authority or durable history]),
    ))
    #points(
      [These are admission/storage and scheduling guarantees. User callback allocations, filesystem blocking, native buffers and VM scheduling remain outside them. Native timers do not create real-time execution guarantees.],
    )
  ])

  #section(title: "Collection batching and failures", lead: "Preserve per-position outcomes and caller-owned retry decisions.", body: [
    #subsection(title: "Collection and overflow", [
      #points(
        [`send` consumes the same body owner as streaming and always closes it. Buffered contains Response(BitArray), trailers and H1/H2/Offline. Complete bodies concatenate accepted chunks; no UTF-8/JSON assumption is introduced.],
        [The body owner counts body bytes as they arrive. The chunk that passes the view's limit ends the exchange: chunks that fit are still delivered, then every read fails with LimitExceeded(ResponseBodyBytes, limit, observed) and the final status. `send` adds the redacted response headers. No operation returns a cut body as a success. #adr(29)],
        [Without a view limit, `send` and `batch` collect up to the configured response-body limit and a streamed body has no cumulative limit; buffered-byte and time limits still apply. `body.collect` supplies its own byte bound to an already opened body, and a smaller view limit still ends it.],
      )
      #behavior(title: "Collection overflow preserves the response head", level: "boundary", area: "Buffered collection")[
        #given[the response head has arrived]
        #when[accepted response bytes exceed the collection limit]
        #then[collection fails and closes the body]
        #then[the failure retains status and redacted response headers]
      ]
      #behavior(title: "A view's body limit holds however the body is read", level: "boundary", area: "Client views")[
        #given[an application passes a client view with a body limit to a library]
        #when[the library streams a response whose body exceeds the limit]
        #then[the library receives the chunks that fit and then LimitExceeded]
        #then[the client stops the transfer]
      ]
    ])
    #subsection(title: "Bounded batch lifecycle", [
      #points(
        [A #term("term-batch") validates input count and concurrency before scheduler startup. Workers own one request's open/read/close lifecycle. At most requested concurrency workers run. Caller death kills its workers; body ownership then releases their HTTP resources.],
        [Results preserve input order regardless of completion order. One request failure occupies only its position. Worker crash conservatively yields RequestFailed(UnknownTransport)/MaybeSent at that position and releases its worker slot.],
        [One shared atomic counter charges retained body bytes before collection keeps a chunk. Overflow fails the crossing response. Once crossed, positions not yet sent fail with BatchBytes/NotSent. Existing workers can settle independently. The counter is monotonic and does not refund failed-response bytes. The batch reads its budget from the client before any worker sends; when the client does not answer by the view's deadline, no request runs and every position carries that DeadlineExceeded/NotSent failure.],
        [The 64 MiB budget measures charged body bytes, not headers, input values, worker stacks or transient concatenation copies. The rejected crossing chunk has already been delivered to a worker. It is not a whole-batch VM allocation certificate.],
      )
    ])
    #subsection(title: "Failure meaning and serialization", [
      #points(
        [#term("term-submission-evidence") is NotSent before the live Gun request call and MaybeSent afterward. One failure after the call is NotSent: Gun answers a request on a connection in its closing state, after the peer's GOAWAY, with `closing` and writes nothing, and it reports that reason for nothing else, so RequestFailed(PeerDraining) is NotSent. #adr(8) #adr(23) Offline scripted failures retain recorded evidence while their telemetry mode is Offline. Closing is local cancellation and never remote rollback.],
      )
      #facts(([Closed Kind], [Reasons grouped here], [Caller action]), (
        ([InvalidInput], [InvalidRequest], [Correct input or settings]),
        ([Refused], [DestinationRejected; ViewDestinationRequired; ConnectionFailed and RequestFailed with ClientSigningFailed], [Choose authorized destination; check the application's own signer]),
        ([Unavailable], [ClientClosed; AdmissionFull; PoolTimeout; RecordingClosed], [May retry if evidence permits]),
        ([Network], [ResolutionFailed; ConnectionFailed and RequestFailed with any other cause], [Inspect typed transport cause and evidence]),
        ([TimedOut], [ConnectTimeout; RequestTimeout; DeadlineExceeded; IdleTimeout], [Retry only under evidence/idempotency policy; never after DeadlineExceeded]),
        ([TooLarge], [Measured LimitExceeded], [Change bounds or consumption policy]),
        ([CancelledLocally], [Closed; Cancelled], [Reconcile application intent]),
        ([Misuse], [ReadConflict; WrongOwner], [Correct ownership/concurrency]),
        ([Playback], [PlaybackMismatch; PlaybackExhausted], [Correct explicit fixture]),
      ))
      #points(
        [Only Unavailable, Network and TimedOut are retryable through `is_retryable`, except DeadlineExceeded: an absolute deadline has passed for every later attempt too. #adr(31) A signer that did not sign is Refused, not Network: the signer returns no reason, so HTTP Gun cannot tell a refusal from an unreachable signing service and never advises another handshake; the application owns the signer and decides. NotSent permits another attempt; MaybeSent requires caller-declared idempotency. This helper does not schedule retries, interpret Retry-After or validate business idempotency.],
        [`error.Reason`, `error.TransportCause`, `error.LimitKind` and `error.RequestProblem` may gain variants, so a caller matches them with a catch-all arm. The changelog lists the variants each minor release adds under a "New variants" heading. `Kind` is closed.],
        [Known transport categories include name resolution, refused/reset/closed/draining connections, certificate/TLS rejection, protocol, dependency header limit, timeout and unexpected protocol. Unknown terms remain UnknownTransport without exposing raw dependency text or stack traces.],
        [`name` is a stable machine identifier; `describe` omits free-form request/config/fixture data. Failure never contains request headers, URL, query or body. Collection may retain response headers after redaction; serialization stores those retained headers. Explicit `with_headers` authors safe data and does not automatically apply a redaction policy.],
        [`to_json` and `decoder` round-trip typed diagnostic data and evidence. Required measured sizes stay distinct from unavailable parser measurements. StartError, request Failure, cassette I/O, RecordError and FinishError remain separate boundaries.],
      )
    ])
  ])

  #section(title: "Playback cassettes and redaction", lead: "Offline sequence ownership and one written data format.", body: [
    #subsection(title: "Playback matching and cursor", [
      #points(
        [`testing.playback` validates complete configuration, whole-byte request/chunk bodies, final statuses 200–599 and estimated script size before starting. It creates a #term("term-playback-session") that takes requests in admission order. Concurrency alone does not select a first-match lookup; a script opts into one.],
        [By default a request is compared with the next unused exchange only. A script played in any order (`testing.in_any_order`) compares a request with every unused exchange and takes the first in script order that matches, so code that reorders its requests replays a script recorded in another order. A used exchange is never matched again within a pass, so identical requests take their exchanges in script order and the replies do not depend on how requests were ordered. A request that matches no unused exchange fails with the position of the first unused exchange and consumes nothing; the session keeps it against each of the first three unused exchanges, in script order, so the verdict shows why each did not match. No unused exchange means exhaustion, as in order. Ordering is a playback setting like ignored headers and is not stored in a cassette. #adr(28)],
        [Exact match keys apply configured redaction to both expected and actual requests. Host and header names become lowercase, a method spelled as another known method (such as `Other("GET")`) becomes that method, empty path becomes slash, ignored headers disappear and remaining headers sort by name while duplicate-name order remains. Method, URI fields and bytes otherwise remain exact.],
        [An explicit custom matcher receives these normalized forms. It owns only equality; common validation, lifetime and response admission still run. A mismatch reports the zero-based position (in order, of the next exchange; in any order, of the first unused one) and consumes nothing. Exhaustion fails without network fallback. Custom callbacks are trusted code and can block the pool.],
        [A script can repeat (`testing.repeating`): once every exchange was used, a new pass starts with every exchange unused, so a non-empty repeating script is never exhausted. In order, the pass ends after the last exchange; in any order, a request matching only exchanges used in the current pass is refused as a mismatch, as in order. Positions stay within the script. Once a pass has completed, every exchange counts as used. Repetition is a playback setting like ignored headers and is not stored in a cassette. #adr(18)],
        [A loaded `testing.Script` (#term("term-script")) is immutable input. Each `testing.playback` call starts a separate client at its first exchange, so one script serves independent runs. Client views share their client's unused exchanges; `with_correlation` changes observation metadata and selects no sequence. Concurrent requests on one client reach matching in admission order.],
        [Offline requests skip destination resolution/address authorization and open no network socket. Required-view selection still applies. Bodies pass the same post-delivery header/byte admission and collection logic with negotiated protocol Offline.],
        [A playback session keeps the first 64 requests it refused by mismatch, with the position and the request of the exchange it was compared against, the first 64 it refused by exhaustion, and a count of every refusal of either kind beyond those. Kept requests, actual and expected, are in match-key form without the headers the script ignores (`testing.ignoring_headers`), so they carry only what the configured redaction leaves. Requests refused before matching, such as invalid, cancelled or expired ones, are not kept.],
        [`testing.verify` returns the kept requests oldest first, the exchanges not yet used in their stored form, and the count of refusals not kept, as a `Verdict`. It reports what reached matching before the call; code under test finishes its requests first. The caller of the refused request still receives its failure. A live or recording client returns `NotPlayback`, a stopped one `ClientStopped`, and one that does not answer before the view's deadline `NotAnswered`. Views share one report. The verdict types are closed: additions arrive as separate functions, never as new fields or variants. #adr(18) #adr(26)],
      )
      #behavior(title: "Playback mismatch preserves the next exchange", level: "boundary", area: "Playback matching")[
        #given[an offline session has an unused next exchange]
        #when[the request does not match it]
        #then[the request fails with the current position]
        #then[the next matching request consumes that same exchange]
      ]
      #behavior(title: "A script played in any order answers reordered requests", level: "boundary", area: "Playback matching")[
        #given[a playback client whose script is played in any order]
        #when[a request arrives]
        #then[it takes the first unused exchange, in script order, that it matches]
        #then[identical requests take their exchanges in script order]
        #then[a request matching no unused exchange fails with the position of the first unused exchange, which stays unused]
        #then[`testing.verify` lists that request against each of the first three unused exchanges, in script order, as adjacent mismatches]
      ]
      #behavior(title: "A repeating script answers past its end", level: "boundary", area: "Playback matching")[
        #given[a playback client whose non-empty script repeats]
        #when[a request arrives after the last exchange was used]
        #then[it is compared with the first exchange again, at position zero]
        #then[no request is refused as exhausted]
      ]
      #behavior(title: "Verify reports what playback refused and left", level: "boundary", area: "Playback matching")[
        #given[a running playback client]
        #when[a test calls `testing.verify` on it or on any of its views]
        #then[the verdict lists the first 64 mismatched requests with their positions and expected requests (in any order, one entry for each of the first three unused exchanges), and the first 64 exhausted requests, oldest first, all in match-key form]
        #then[refusals beyond the first 64 of each kind are counted in the verdict and not listed]
        #then[the verdict lists the exchanges not yet used, in order, and none once a repeating script has completed a pass]
        #then[an empty verdict with no refusals dropped means every request that reached matching before the call matched, and every exchange was used]
      ]
    ])
    #subsection(title: "Cassette schema and bounded file input", [
      #points(
        [A #term("term-cassette") has a format marker and an exchanges array. Each exchange has a request target, method, ordered header pairs and body; its reply is reject(failure) or response(status, headers, chunks, ending). Ending is finished(trailers), aborted(failure) or abandoned.],
        [HTTP Gun writes and reads marker `http_gun: 3` only. Any other integer marker, 2 included, produces UnsupportedVersion. The decoder ignores layout. Whole bytes are stored as text when they are valid UTF-8 without a newline, as lines when they are valid UTF-8 containing a newline (the strings between newlines, rebuilt by joining with a newline) and as base64 when they are not UTF-8. Every body and chunk decodes to exactly the bytes that were encoded. #adr(19)],
        [A request's scheme, host, port, path and query are stored as separate fields and read back as stored, with no URL parsing, so every request admission accepts reads back exactly; a stored target admission would refuse is Corrupt. #adr(19)],
        [A body object decodes as the first of text, then base64, then lines that decodes; other fields are ignored, and an object for which none decodes is Corrupt. Lines decode only as an array of at least two strings. Invalid required fields, methods/URLs, header-pair shapes or final status are Corrupt too.],
        [Parse does not perform the playback script-data budget check until playback startup.],
        [The codec owns one text layout and every piece of it: laid out over many lines, indented by nesting, a header pair, a chunk or a body line on a line of its own, and a final newline; a body or chunk object, an ending and a reject open on their field's line, and a stored failure stays on one line. Separators lead the element they precede and a closing bracket depends only on whether the array held an element, so a streamed writer needs no lookahead. The recorder writes only fragments the codec makes, so its file has the codec's layout; how the recorder charges them is in Reservation order and acknowledged writer. A caller loading files in this layout sets `max_bytes` for their stored size, which the layout makes larger than schema 2. #adr(19)],
        [`cassette.encode` lays a script out and nothing else: it applies no redaction, so `encode(parse(text))` of a recorded schema 3 file is byte-identical to it, and a hand-built script whose target a client could not send encodes to text `parse` refuses. Keeping credentials out of a file belongs to recording and to `cassette.redact`. This relies on the method and a stored failure each writing back the text they were read from. Schema 2, the earlier format, is not read: its files are converted by parsing and encoding them on the last commit that read both schemas, which the changelog names, and the refusal's description points there rather than carrying the commit itself. #adr(19)],
        [One codec step owns the stored form of an exchange under a redaction: the request through the request redaction, response headers, trailers and the headers a stored failure holds filtered, a rewritten response body held as one chunk. `cassette.redact` exposes it; encoding does not apply it.],
        [`cassette.redact` maps a script to a script, keeping its matching settings. Comparing the result with the stored exchanges shows what a policy that contains the old one would still change; `cassette.encode` of the result gives the cleaned text of an old cassette without a live run. The consumer writes that text itself, without the recorder's atomic publication or file mode, and cleaning a file does not withdraw a secret already published in it or its history.],
        [`parse(text, max_bytes)` checks encoded string size before JSON decoding. `load(path, max_bytes)` uses raw reads of at most max_bytes plus one without read-ahead. A negative file limit clamps to zero. Empty/non-UTF-8/malformed data is corrupt; missing and I/O failures remain typed.],
      )
      #behavior(title: "A cassette gives back every body byte for byte", level: "boundary", area: "Cassette schema")[
        #given[a recorded or encoded exchange whose bodies and chunks hold any bytes]
        #when[the cassette is loaded and replayed]
        #then[every request body and response chunk reads back exactly as it was stored, whatever its line ends, final newline, emptiness or encoding]
      ]
      #behavior(title: "A recorded cassette is already in the codec layout", level: "boundary", area: "Cassette schema")[
        #given[a cassette published by a recording]
        #when[it is parsed and encoded again]
        #then[the text is byte-identical to the published file]
      ]
      #behavior(title: "A schema 2 cassette is refused with conversion guidance", level: "interface", area: "Cassette schema")[
        #given[a cassette with marker 2, the earlier format]
        #when[it is loaded or parsed]
        #then[it is refused as an unsupported version, and the error's description names the schema, the releases that wrote it, the conversion step and where the conversion commit is recorded]
      ]
    ])
    #subsection(title: "Secret ownership and whole-body rewriting", [
      #points(
        [#term("term-redaction") holds a header deny-list that always removes authorization, proxy-authorization, cookie, set-cookie, x-api-key, api-key, x-goog-api-key, x-auth-token, x-access-token, x-amz-security-token and x-csrf-token. Added header names are case-insensitive and affect stored request/response headers, trailers and collected failure headers.],
        [One normalized credential-name list (the credential list) serves query parameters, form pairs and JSON keys. Names compare after percent-decoding (plus as space), lowercasing and removing `-` and `_`. Listed names keep their original encoded spelling with value REDACTED. Parameter order and all unselected query bytes remain exact. The default list holds key, api_key, apikey, access_token, token, client_secret, code, refresh_token, id_token, signature, sig, x-amz-security-token, x-goog-api-key, x-amz-signature, x-amz-credential, password, secret and authorization; `with_query_parameters` and `with_body_fields` both add to it.],
        [Default field redaction selects by the body's content-type header. A form body applies the query rule to pairs split at `&` and `;`. A JSON or +json body is byte-scanned, not decoded: the value after a listed object key, at any depth, becomes the string REDACTED and every other byte remains, so repeated redaction is stable. Key escapes are not decoded; the value of any key containing a backslash escape, or not UTF-8, is replaced whatever the key spells. Form and JSON redaction fails closed: a non-UTF-8 form body, JSON that does not scan (an unterminated string or missing value, as in a truncated or aborted body) and a body above 16 MiB become the whole body REDACTED-UNPARSABLE. Other content types remain unchanged. Field redaction runs before any body hook.],
        [A body hook rewrites each request body and each response body as a whole. Recording holds response chunks within its capture budget then stores one rewritten chunk, so split secrets are visible to that hook. Form and JSON response bodies are held the same way for field redaction, unless `request_fields_only` is applied and no body hook is set, when a response body keeps its received chunks and is not held. A later hook replaces the earlier one. The live request/response delivery remains unchanged.],
        [Matching applies the same hook to expected and incoming request values. Callbacks own their execution time, allocations and retained captures. There is no general secret detector or callback sandbox.],
        [Matching therefore treats a redacted query value or body field as equal to any live value.],
        [A redaction can keep response bodies as received: once `request_fields_only` is applied, credential fields are replaced in request bodies and the query only, and a response body is stored unchanged apart from the body hook. Without it, the default replaces credential fields in both directions. A consumer that keeps responses this way owns keeping secrets out of them. #adr(18)],
        [A redaction can keep named fields in JSON request bodies: once `keeping_request_body_fields` names a field, compared as other names are, a JSON request body keeps the value after that object key, at any depth, even when the credential list holds the name, whichever call added it. The names belong to the redaction, so they apply to every request a client records or compares. A kept key written with an escape is still replaced, and credential keys inside a kept value are still replaced. Form bodies keep the full redaction, percent-encoded names included, because they carry credentials such as an OAuth authorization `code`. Query parameters, headers and response bodies are redacted as before, so the query keeps the value REDACTED, a credential header is never kept, and a response body is still governed by the default or by `request_fields_only`. Repeated calls add names; keeping a name the credential list does not hold changes nothing. Matching applies the same redaction to both sides, so a kept field is compared exactly. A script built with `testing.exchange` stores its request under the default redaction, so a playback client that keeps a field refuses every request carrying that field, even an identical one; `testing.exchange_under` stores the request under a given redaction, so a script built with the playback client's redaction expects the kept value as a recorded or parsed cassette does. A consumer that keeps a field owns keeping secrets out of it. #adr(27)],
        [A redaction can keep request headers by allow-list, with names compared without case. Once the allow-list is switched on, even with no names, a stored or compared request keeps only the named headers and `content-type`. The deny-list still applies after the allow-list, so a named credential header is removed. Repeated calls add names. Response headers, trailers and the response headers a failure keep follow the deny-list alone. Adding deny-listed headers or credential names, or switching on an allow-list, never stores more. `request_fields_only` and `keeping_request_body_fields` are the two calls that store more, and the caller then owns keeping secrets out of what they keep; neither can be undone on a redaction, and applying `request_fields_only` twice changes nothing more. #adr(18) #adr(27)],
        [An allow-list removes the dropped headers from matching on both sides, so a change in an unlisted request header no longer makes a cassette stale. Files recorded under an allow-list lack those headers; matching them without the allow-list needs a re-record, ignored headers, or a matcher that compares only the header names the expected request holds.],
        [A request-body rewrite applies to request bodies only, wherever a request is redacted: storage and both sides of matching, after field redaction and the body hook. It never touches a response. A later rewrite replaces the earlier one. #adr(18)],
        [Matching redacts an already stored request again, and `cassette.redact` re-applies a policy to stored data. Both are exact only when redacting a stored form once more changes nothing: field redaction leaves the body hook's and the rewrite's output unchanged, the body hook leaves the rewrite's output unchanged, and each returns its own output unchanged. Redacting twice and comparing tells an unstable redaction from policy drift.],
        [Headers not on the deny-list (under an allow-list, only the named request headers and the content type), query parameters and body fields not on the credential list, JSON request-body fields named with `keeping_request_body_fields`, and other body data remain in fixtures and in a playback verdict, whose actual requests come from the code under test, so a verdict shows the kept values of the requests it refused. Safe logging of failures and observations does not imply that user-supplied fixtures, verdicts printed by tests, callback state, native VM crash data or arbitrary application logs contain no secrets.],
      )
      #behavior(title: "An allow-list keeps credentials out and replies whole", level: "boundary", area: "Redaction")[
        #given[a redaction that keeps named request headers]
        #when[a request is stored or compared]
        #then[only the named request headers and the content type remain]
        #then[a named credential header is still removed]
        #then[response headers, trailers and the headers a failure keeps follow the deny-list alone]
      ]
      #behavior(title: "Requests-only field redaction keeps answers exact", level: "boundary", area: "Redaction")[
        #given[a redaction with `request_fields_only`]
        #when[an exchange whose request and JSON response both hold a listed field is recorded and replayed]
        #then[the stored request field is replaced]
        #then[the response body replays exactly as received, chunk for chunk]
      ]
      #behavior(title: "A kept request-body field replays exactly", level: "boundary", area: "Redaction")[
        #given[a redaction that keeps a named request-body field the credential list holds]
        #when[an exchange whose JSON request and JSON response both hold that field is recorded and replayed]
        #then[the stored request keeps the field's value, while the query parameter of that name is still replaced and the credential headers are still removed]
        #then[a form request body of that name is still replaced]
        #then[the stored response field is replaced under the default]
        #then[playback refuses a request whose kept field differs and answers an identical one]
      ]
      #behavior(title: "A request-body rewrite never changes a recorded answer", level: "boundary", area: "Redaction")[
        #given[a redaction with a request-body rewrite]
        #when[an exchange is recorded, redacted with `cassette.redact`, or matched]
        #then[every request body is rewritten]
        #then[every response body is stored and replayed exactly as a redaction without the request-body rewrite leaves it]
      ]
      #behavior(title: "Redacting stored data matches what a recording stores", level: "boundary", area: "Redaction")[
        #given[a loaded script and a redaction]
        #when[the script is redacted]
        #then[each exchange equals what a recording under that redaction stores for the same live exchange]
        #then[an exchange already stored under that redaction is unchanged when redacting its stored form once more changes nothing]
      ]
    ])
  ])

  #section(title: "Recording and filesystem publication", lead: "Capture completion is separate from HTTP completion.", body: [
    #subsection(title: "Reservation order and acknowledged writer", [
      #points(
        [`cassette.record` validates configuration and capture options, creates one exclusive sibling staging directory and applies mode 0700 before request data is stored. Every staged file, including the assembled cassette, receives mode 0600 at creation before data is written, and publication keeps that mode. It then starts the recorder and live pool. Failed pool startup discards the recorder's staging area.],
        [Each #term("term-capture-reservation") receives a zero-based position before live execution. Concurrent completion writes separate exchange spool files; final assembly follows reservation order. Capacity/policy/connect/open failures can be recorded as reject outcomes. Refusals preceding capture reservation are not stored exchanges.],
        [The recorder has one active writer and an admitted job queue. The budget is charged on the bytes the file will hold and also on whole-body redaction input while it is held, so it is an upper bound on the file size: held bytes stay charged after the rewritten body is. It charges the envelope, with its longer closing, when the recording starts, refusing with CaptureLimit a budget that cannot hold it; each separator with its exchange's reservation; and the request, head, chunk and terminal fragments before enqueue. A caller whose session needs more than the 16 MiB ceiling splits it into several recordings. Body owners wait for capture acknowledgment before delivering successful data or demanding more.],
        [Acknowledgment follows completed normal write and file close. There is no delayed-write buffer or fsync guarantee. Capture failure detaches recording from HTTP; live outcomes continue independently. A recorder closed by accepted finish refuses new requests with RecordingClosed; a broken capture may let live requests continue uncaptured.],
        [A body with pending capture acknowledgment after HTTP EOF can retain its timer until capture settles. Deadline may separately abandon capture without retrospectively changing completed HTTP. Capture is not an eager HTTP reader and cannot drain an unread response to make finish succeed.],
      )
    ])
    #subsection(title: "Finish waiter and publication commit", [
      #points(
        [Nonpositive finish waits request immediate completion. Active unfinished capture returns Busy without closing new reservations. Positive waits close reservations, wait for all streams/jobs and initiate final assembly. Only one waiter is accepted; concurrent contention returns Busy.],
        [WaitTimeout or waiting-process death removes only the waiter. Closing/Sealing continues; a later finish sees the final result. The recorder's creator death interrupts unfinished capture. Normal live-client stop does not itself discard completed capture; abnormal client loss interrupts it.],
        [Sealing builds a complete JSON file beside the destination from bounded spool reads, writing only codec fragments already charged. A recording that refuses to replace publishes by hard link; one that replaces publishes by rename. No check-then-overwrite fallback exists. AlreadyExists and other I/O causes remain explicit. #adr(5)],
        [#term("term-publication") is atomic on a filesystem supporting the selected link/rename operations. Cross-filesystem publication and power-loss survival are not promised. Published data is complete; interrupted staging data is not a replayable cassette.],
        [Abort is local to capture and leaves the live client usable. It cannot undo an already committed filesystem operation. The actor only observes publication through writer acknowledgment, so an abort/owner-loss race after atomic commit can leave a visible file while finish reports interruption. No stronger transaction barrier is inferred.],
      )
      #behavior(title: "Finish wait expiry preserves finalization", level: "boundary", area: "Recording finalization")[
        #given[accepted finalization is waiting for existing exchanges]
        #when[the finish wait expires]
        #then[the caller receives WaitTimeout]
        #then[finalization continues without accepting new reservations]
        #then[a later finish can observe its final outcome]
      ]
    ])
    #subsection(title: "Failure cleanup and operational limits", [
      #points(
        [Write failure, capture overflow, abandoned reservation, failed publication, abort, owner loss and recorder crash trigger staging cleanup. A janitor monitors recorder death. Cleanup kills the active writer and waits up to 200 milliseconds before allowing a separate cleaner to wait for its exit.],
        [The actual removal primitive deletes only direct files or empty child directories, then the staging directory. It never recursively traverses unknown nested data. Removal errors are ignored. Unremovable entries, a blocked writer and VM termination can leave data behind. The cleanup promise strength is unresolved in Pending updates. #adr(10)],
        [file_streams supplies explicit Raw/Exclusive writes and bounded raw reads. simplifile supplies permission, hard-link, rename and file deletion. Scope helpers close handles on exceptions before re-raising. When both normal operation and close fail, the primary operation failure takes precedence.],
        [Runtime leftovers in a #term("term-staging-directory"), named with the destination's `.http-gun-` staging suffix are safe to remove after the writer/recorder no longer owns them. Applications decide artifact retention and privacy. No directory sync or remote object-store publication port exists.],
      )
    ])
  ])

  #section(title: "Observation and composition ports", lead: "Identity and milestones carry facts without granting authority.", body: [
    #subsection(title: "Milestones and delivery selection", [
      #points(
        [Lifecycle event path is `http_gun/lifecycle`. Its typed metadata carries #term("term-request-id"), optional caller correlation, optional client label, Live/Recorded/Offline mode and a milestone. Timing is monotonic VM-local milliseconds.],
      )
      #facts(([Milestone], [Authority], [Observed fact]), (
        ([AdmissionEntered], [Pool], [Validated invocation received before admission/capture reservation]),
        ([AdmissionWaiting], [Pool], [Invocation entered finite waiting/preparation work]),
        ([AdmissionGranted], [Pool], [Eligible lease selected or offline exchange matched]),
        ([GunCallReturned], [Body owner], [Asynchronous Gun API returned; no transport write/receipt established]),
        ([ResponseHeaders(status)], [Body owner], [Final head passed admission]),
        ([HttpTerminated(outcome)], [Body owner or rejecting pool], [Complete, LocallyCancelled, DeadlineExpired or Failed]),
      ))
      #points(
        [No lifecycle event contains URL, query, header, body, credentials or raw dependency terms. There are no per-chunk events by default. Labels and correlation are application-supplied metadata and must themselves be safe.],
        [Default Emit calls `sinal.emit` and follows application routing. Without a route, user handlers run synchronously inside pool/body actors and can delay requests and timers. A configured direct forwarder isolates delivery; full/unavailable forwarding is best effort and its result is discarded. Silent emits nothing. #adr(6)],
        [HTTP Gun creates no collector, retained timeline, forwarding mailbox or export queue. Applications supervise and bound forwarders and history. Observation arrival order across pool/body processes is not a request-order guarantee. Abrupt actor/VM death can omit terminal notification.],
        [Events are unsuitable for effect correctness or retry permission. Complete means HTTP EOF rather than application consumption or successful publication. Offline never emits a live Gun submission milestone. Recording persistence is a separate authority.],
      )
    ])
    #subsection(title: "Caller and extension obligations", [
      #points(
        [An application routes the `http_gun` event prefix to a forwarder at startup so handlers never run inside the pool. A node-wide handler sees the events of every client, including those libraries own, and filters on the client label.],
        [A library receiving a view reads `http_gun.correlation` and copies it into its own event vocabulary. It preserves caller settings. A library owning a private client labels it with the library name; silence is an explicit alternative. Application startup owns route installation and removal.],
        [Resolver, body redactor, playback matcher and scoped response callback are the variable-behavior ports. Common client admission, failure evidence and actor cleanup remain local to HTTP Gun. Callback authors own finite captured state and resources they spawn; custom matcher/redactor execution is not isolated by a timer.],
        [Record-and-replay consumers own mapping volatile values back into replies, choosing a cassette per concurrent run, refusing to publish a recording that captured a transient failure, guarding who may record and driving re-records. #adr(18)],
        [Provider adapters own authentication, request encoding, expected status/media type, cumulative semantic response bounds, SSE/provider framing and outcome reduction. MCP clients own MCP correlation/protocol semantics. OIDC clients own URL/trust restrictions and identity validation. No shared retry/runtime/error/durability abstraction is introduced.],
        [Body transfer has no public operation. An async consumer opens inside the process that will read. Introducing transfer would require revocation, in-flight read, death and cancellation semantics; it is not inferred from body copying.],
      )
    ])
  ])

  #section(title: "Foreign boundary and dependency upgrades", lead: "Translate native operations without moving policy out of Gleam.", body: [
    #facts(([Bridge], [Allowed responsibility], [Upgrade-sensitive contract]), (
      ([Gun bindings], [Start/open/request/update_flow/cancel/close, supported info lookup and terminal event forwarding], [Asynchronous request submission; protocol choice; no replay; H1 state_name inspection; terminal cause sent to the original owner before Gun exits]),
      ([Event conversion], [Up/down/head/data/trailers/inform/upgrade/settings conversion to typed events], [Structured error shapes; H2 pseudo-header counting; initial capacity changes]),
      ([Runtime primitives], [Monotonic time, atomic batch counter, exception-safe scopes and address/DNS conversion, OTP PEM/DER identity admission and the signer adapter with its refusal flag], [VM-local clocks; whole-byte/IP conversion; narrow trusted boundaries]),
      ([Filesystem primitives], [Unique directory candidate, direct-entry cleanup], [Exclusive creation remains in Gleam; nonrecursive best-effort removal]),
    ))
    #points(
      [No handwritten Erlang pool, body server, recorder server, DNS admission server or protocol parser exists. Native exception classification returns bounded recognized causes and UnknownTransport. Internal module visibility is documentation organization rather than an import-security boundary; opaque capability construction and actors enforce authority.],
      [Gun range is 2.6.0 inclusive to 2.7.0 exclusive. Cowlib range is 2.21.0 inclusive to 2.22.0 exclusive. Patch ranges permit security updates while minor changes require deliberate audit. The committed manifest selects the tested minimum; latest-patch isolated resolution exercises the other end. #adr(7)],
      [Undocumented assumptions are H1 `gun:info` state_name connected; reason terms inside gun_error/gun_down; Gun terminal event callback before process exit; source-reviewed request return timing; H2 max_headers including status; and test-only cow_http2/cow_hpack calls. Unknown state rejects reuse; unknown reasons lose precision rather than becoming safe-retry evidence.],
      [Widening a range requires inspecting each assumption, updating decoding only under an accepted contract, running minimum/latest full gates and qualifying public consumers. A changed test helper API can break H2 evidence and must not be mistaken for a production protocol change.],
    )
    #subsection(title: "Native assumption inventory", [
      #facts(([Assumption], [Source], [Behavior if it changes]), (
        ([`gun:info/1` returns `state_name: connected` and protocol `http` for a reusable H1 connection], [`src/http_gun_ffi.erl:reusable/1`], [A missing or unknown state refuses reuse; the replacement connection stays before submission]),
        ([Structured `gun_error` and `gun_down` reasons], [`cause/1`, `decode/1`], [UnknownTransport loses detail; an unknown reason never yields NotSent]),
        ([Gun calls its event handler with the terminal reason before process exit], [`src/http_gun_event_h.erl:terminate/2`; Gun `terminate/3`], [The original owner and typed reason are retained when the owner installs its monitor after Gun exits]),
        ([The request call returns asynchronously before socket processing], [`request/5`; reviewed Gun request implementation], [MaybeSent begins at invocation; no hidden retry]),
        ([With reconnection disabled, a connection in its closing state answers each request with `{gun_error, _, StreamRef, closing}` and writes nothing; no other path reports `closing`], [Gun 2.6.0 `gun:closing/3` request and headers clauses; `cause/1`], [RequestFailed(PeerDraining) is NotSent and retryable for any method]),
        ([H2 header count includes `:status`], [`open/10`; Gun and Cowlib source], [Ordinary-header admission stays exact after parsing]),
        ([Settings-change notification and peer stream capacity], [`decode/1`; `internal/pool.gleam`], [No H2 stream opens before initial SETTINGS; a reduction blocks new admission]),
        ([Test-only `cow_http2` and `cow_hpack` operations], [`test/http_gun_h2_server.erl`], [The H2 test server is requalified before any H2 behavior claim]),
        ([OTP calls a key's `sign_fun` as `Fun(Message, DigestType, Options)` with iodata, a SHA-2 atom and either no options or PSS padding, salt length and MGF1 hash in that order; it turns an `error` exception into a fatal `handshake_failure` alert and logs only its reason and arity-only stack at `info`], [`src/http_gun_ffi.erl:sign_fun/2`; `client_identity.rsa_request`; OTP `ssl_handshake:digitally_signed/5`, `public_key:sign/4`], [An unrecognised call is refused, so the opening handshake fails with ClientSigningFailed; a changed failure class could reach the ssl process as a crash]),
        ([OTP registers a client TLS 1.2 session under the SNI name and selects one by the connected address; a server that verifies clients resumes none unless configured to], [OTP `tls_dtls_client_connection:host_id/2`, `ssl_session:select_session/4`, `ssl_config:opt_reuse_sessions/3`], [Named hosts would start resuming and sign less often; the mTLS consumer reuse group fails first]),
        ([Gun calls `tls_handshake_end` with an `error` key when the opening handshake fails and without it when it succeeds, before any later event], [`src/http_gun_event_h.erl:tls_handshake_end/2`; Gun `normal_tls_handshake/4`, `tls_handshake/3`; `test/http_gun_event_handler_test.gleam`], [A success reported with an `error` key would keep the flag, so a later termination after a renegotiation refusal would read as ClientSigningFailed; a failure without one would lose ClientSigningFailed]),
        ([An own alert during a peer-initiated TLS 1.2 renegotiation closes the socket without a message to an active-once owner], [OTP `ssl_gen_statem` own-alert handling, observed on OTP 29 `ssl` 11.7.8], [A refusal would surface earlier as a lost connection instead of at the request timeout]),
        ([Gun wraps a post-handshake TLS alert as `{closed, {tls_alert, {Alert, Detail}}}` for stream owners], [Gun `gun_http:close_reason/1`, `gun_http2:close_reason/1`], [The nested recognized cause is decoded without exposing `Detail`; MaybeSent is preserved after submission]),
      ))
      #points(
        [A range widening runs the full gate on the committed minimum and on the newest admitted patches through the isolated environment. CI selects latest patches with `HTTP_GUN_DEPENDENCIES=latest`, which also moves Sinal to the newest version its range admits, so the committed lock holds the oldest admitted Sinal and the latest gate the newest. The selected root Gun and Cowlib versions are imposed on the disposable ordinary, async, mTLS and stdlib consumer copies; the gate fails when a resolved consumer differs and retains the manifests under `build/evidence/manifests`.],
        [Public consumers and explicitly selected downstream checkouts are requalified when a public contract changes. Qualification uses no provider credential and patches no dependency.],
        [The runtime matrix qualifies the Gleam OTP and Erlang process APIs that own native lifetime. A separate consumer build and the complete fast suite run at the advertised stdlib lower bound and at the selected current version. The disposable lower-bound package resolves a Gleeunit version compatible with its stdlib inside the existing dev-dependency range and retains that manifest. Authored Erlang warning rejection stays separate from upstream diagnostics, so an older stdlib can emit OTP deprecation diagnostics while package-owned source still passes `erlc -Werror`.],
        [`file_streams` preserves explicit Raw reads without read-ahead, Exclusive writes and close error reporting. `simplifile` preserves hard-link and rename publication and permission semantics. A check-before-create helper never substitutes for exclusivity. A durability promise beyond atomic visibility requires its own supported-platform contract, because file sync alone does not establish directory-entry persistence.],
      )
    ])
  ])

  #section(title: "Validation and retained capability scope", lead: "Observable tests establish boundaries; preserved intent remains visible.", body: [
    #subsection(title: "Evidence and tests by boundary", [
      #facts(([Boundary], [Executable evidence], [What it establishes]), (
        ([Ordinary and API adoption], [`examples/ordinary`, README tests, type rejection in dev/consumers], [Common calls, advanced views, caller errors, opaque capability use through public imports]),
        ([HTTP/H1/TLS], [test request/stream/reuse/trust/destination wire suites; local Erlang servers; separate mTLS consumer], [Binary/status/header/trailer fidelity, reuse, deadlines, policy, write cleanup]),
        ([H2], [Controlled H2 server plus dev/nghttpd], [Actual negotiation/shared socket, peer capacity, cancellation and GOAWAY boundaries]),
        ([Lifecycle and async], [Timeout/pool/adoption suites; examples/async], [Read conflicts, owner death, supervision, local wait, blocked sink and cancellation]),
        ([Cassette and capture], [Cassette/recording/fault suites], [Strict order, byte codec, terminal failures, redaction, capture independence and atomic publication]),
        ([Finite resources], [Runtime resource tests and local load scenarios], [Admitted counters, captured budgets and observed scaling under stated environment]),
        ([Dependency boundary], [FFI warning build, min/latest CI, stdlib boundary checks], [Supported source compatibility and native helper assumptions]),
      ))
      #points(
        [Gun/Cowlib source and protocol behavior are authoritative for transport mechanics. Dream, ReqCassette, Gleam HTTPc, Mint and Finch supply scoped scenarios and comparison methods. They are not complete parity oracles. #lnk("../ORACLE.md")[The oracle document] pins each reference and states what is compared; attribution, hashes and raw receipts remain with executable evidence. #adr(1)],
        [Source inspection, inspired tests, faithful ports and differential execution are distinct evidence classes. Real H2 sharing cannot be proven by two H1 sockets or script playback. Performance samples establish only their workload/runtime measurements.],
        [Normal gates use local HTTP/TLS/H2 servers, temporary files and no provider credentials. Loopback access is enabled explicitly by each local test client.],
      )
    ])
    #subsection(title: "Validation profiles and gates", [
      #points([The full gate compiles and executes every runnable example package against the current HTTP Gun source, including the comparison package's behavioral contracts. Timing benchmarks remain in scheduled qualification.])
      #facts(([Profile], [Command], [Content]), (
        ([Fast], [`./dev/env sh dev/gate fast`], [Gleam build/tests and native warnings]),
        ([Full], [`./dev/env sh dev/gate full`], [Fast plus stdlib edge versions, ordinary/async/mTLS consumers, real nghttpd HTTP/2, load behavior assertions]),
        ([Matrix], [`sh dev/matrix`], [Each selected runtime shell qualifies in isolation]),
        ([Soak], [`sh dev/gate soak`], [Ten-minute local nghttpd soak in the extended workflow]),
      ))
      #points(
        [`dev/env` enters the pinned Nix shell. A #term("term-validation-profile") selects the checks and evidence of one gate run. `dev/gate` builds an isolated validation copy unless it already runs inside that gate; normal gates consume no sibling working copy. CI checks formatting with `nix flake check` and runs the imported `nix run .#design-gate-check -- docs/design .` directly. Ignored local credential files never enter Nix source snapshots. #adr(14)],
        [The Nix checks enforce canonical Gleam, Nix, Markdown, YAML and Python formatting. Formatting excludes generated build, render and PDF output, and retained `docs/evidence` data. Compiler-negative fixtures live only in temporary consumer copies.],
        [`dev/compile-native` compiles authored Erlang, including both consumers' FFI and copied local servers, with `erlc -Werror`.],
        [`test/http_gun_benchmark.gleam` runs eleven local load scenarios and asserts connection sharing, connection bounds and transferred bytes. Ordinary test process exit status determines success. Source-shape, bespoke documentation, checker-control and performance-threshold gates are removed. Shared pinned Snips synchronizes README excerpts from compiled and tested examples; no repository-local equality checker is retained. #adr(16)],
        [Each gate run replaces `build/evidence`, so logs cannot silently include an earlier run. Commands stream output directly; `build/evidence/manifests` keeps resolved dependency selections and harnesses may retain protocol observations. Command exit status determines success.],
        [CI runs six full-gate lanes (OTP 27, 28 and the default OTP 29 shell, each with the committed minimum and the newest admitted Gun/Cowlib patch). One job checks formatting, the design and README snippets alongside the matrix. The final CI job requires success from both. Pushes to `main`, pull requests and manual dispatches run CI with pinned actions, read-only repository permission, superseded-run cancellation and bounded job times. Matrix evidence is retained for 14 days.],
        [A weekly or manual extended workflow runs the soak, native ARM64 full qualification and the pinned public comparison harness, retains results for 30 days and reports its own final status. Measurements impose no performance threshold.],
      )
    ])
    #subsection(title: "Public consumers and local fixtures", [
      #points(
        [`examples/ordinary` compiles as its own package. One runnable module per topic is the usage reference: configuration and validation, client views with streamed bodies, limits and batches, destination policies and tenants, scripted playback with redaction, and the supervision, failure, observation and record/replay flow. The full gate builds and runs them, and README snippets compile in the fast gate, so a changed name or behavior fails a gate. Its cancellation checks exercise retained application and operation tokens before submission, while queued and during a live response; duplicate addition, replacement, source-token independence and borrowed-client reuse are separate assertions.],
        [`examples/mtls` runs ephemeral RSA and EC identities against a real local TLS peer. It qualifies H1/H2 authentication, rejection, recovery, per-client connection isolation, snapshot reconnection, rotation, unchanged server and destination checks and credential-free capture. Signer identities keep the RSA key in a separate actor; it qualifies PKCS#1 v1.5 (TLS 1.2 with a PKCS#1-only certificate request) and PSS (TLS 1.2 defaults, TLS 1.3, H2), one signature per full handshake with none for connection reuse or IP-literal session resumption, a further signature on renegotiation, refusal and panic as ClientSigningFailed, a mismatched key as the server's refusal, a renegotiation refusal ending at the request deadline, and the connect timeout ending a slow signer's handshake. This is local native evidence, not provider certification.],
        [`examples/async` owns the bounded application job recipe: worker lifetime, synchronous sinks and cancellation. Its worker opens and reads the body through `with_response` in one process, runs the sink before the next read and holds no forwarding loop or body mailbox. Early Stop returns the observed prefix, a guardian kills the worker when its creator dies, and shutdown cancels, waits a finite grace and kills only that worker.],
        [`dev/check_downstream.py` explicitly selects current LLM Wire source and builds isolated copies of its local dependency closure. Credential names are excluded before reading or copying source, and no command runs in a sibling checkout. Output contains HTTP observations rather than a custom provenance receipt. This opt-in integration check stays outside ordinary validation.],
        [Local Erlang HTTP, H2 and TLS servers use the test certificates; `dev/ip-fixture` generates the IP-SAN case. `dev/nghttpd.py` drives the development nghttpd package for real peer-capacity and trailer checks and owns no provider semantics. A native connection-refusal regression waits for Gun to exit before installing a second monitor, so the monitor reports `noproc` while the preceding terminal event retains ConnectionRefused.],
        [`build/evidence` holds current runtime output. `docs/evidence` preserves the raw source, hash and measurement data that `docs/ORACLE.md` and `docs/BENCHMARKS.md` cite; those paths carry no design contract. `NOTICE`, dependency licenses and fixture attribution remain authoritative for source reuse.],
        [Runtime playback reads schema 3 only and never migrates or rerecords. The changelog names the commit that converts a schema 2 cassette.],
      )
    ])
    #subsection(title: "Comparison and benchmark method", [
      #points(
        [The comparison harness in `examples/comparison` contrasts the HTTP Gun and Dream public APIs over local HTTP/1.1 servers. Its adapter retains status, error and body differences and gives the workload driver one call shape. Its contract suite covers binary responses, status handling, duplicate headers, trailers, local TLS, early closure, owner exit, explicit callback cancellation and disk record/playback; these are behavior observations separate from timing.],
        [Each timing case uses three fresh BEAM VMs, warms the transport and alternates client order. Elapsed time excludes compilation and VM startup. The sampler reads whole-VM memory, mailboxes, processes and ports about every 10 ms and can miss short peaks; connection counts are distinct server-side identities, not peak simultaneous sockets.],
        [The harness runs the current HTTP Gun source, so a rerun produces new evidence rather than reproducing retained source hashes. Three local H1 trials establish neither a performance ranking nor a latency or allocation guarantee. #adr(13)],
        [#lnk("../ORACLE.md")[The oracle document] holds the pinned references and the comparison classification, and #lnk("../BENCHMARKS.md")[the benchmark document] holds the run commands and the dated retained measurements. The two link each other; this design states the method rules and never a result.],
      )
    ])
    #subsection(title: "Retained extensions and explicit exclusions", [
      #points(
        [Streamed uploads, redirect following, decompression, proxies, cookie/cache adapters and generic SSE framing remain intended extensions with their contracts in Pending updates. The present facade returns buffered uploads, redirect statuses and encoded response bytes directly. #adr(9)],
        [WebSocket, HTTP/3, server-framework, automatic application retry, transfer recovery and agent continuation remain outside package ownership. Gun's broader capability does not expand this facade implicitly.],
        [A broader extension must preserve process/body ownership, address checks on new routes, one-attempt evidence, finite admission and independently reported capture. Cross-package consumers prove the public extension from their own package before facade acceptance.],
      )
    ])
  ])
]
