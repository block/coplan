## One payment, four outcomes

Switch between the four routes while a payment is in flight. A duplicate returns the original receipt without another write. If Redis is unavailable, the ledger checks the key itself. On **Failover**, the backup takes writes after promotion. Select **Gateway** and choose **Explore subsystem** to look inside.

::: {.component #outcomes type="diagram" uses="diagram-architecture@1 diagram-explore@1" title="Four payment routes"}

const { pool, loadBalancer } = await import("diagram-architecture")
const { explore } = await import("diagram-explore")
diagram(explore({
  zones: {
    shop: { label: "In store", icon: "network", color: "teal" },
    cloud: { label: "Payments cloud" }
  },
  nodes: {
    reader: { label: "Reader", detail: "Terminal 04", icon: "device", zone: "shop" },
    api: {
      label: "Gateway", detail: "POST /sales", icon: "gateway", zone: "cloud",
      inspect: "Routes each payment by its idempotency key.",
      subsystem: {
        nodes: {
          lb: loadBalancer("Ingress"),
          workers: pool("API", 3, { detail: "Stateless" }),
          keys: { label: "Keys", icon: "key", color: "violet" }
        },
        edges: [["lb", "workers"], ["workers", "keys"]], animate: true
      }
    },
    cache: { label: "Redis", detail: "24 h TTL", icon: "cache", color: "violet", zone: "cloud",
      inspect: "A cache hit returns an existing receipt. A miss requires a ledger check." },
    ledger: { label: "Ledger", detail: "Primary", icon: "database", color: "teal", zone: "cloud",
      inspect: "Enforces uniqueness even when the cache is offline." },
    replica: { label: "Backup", detail: "Secondary", icon: "server", color: "pink", zone: "cloud",
      inspect: "Accepts writes only after promotion and fencing of the previous primary." }
  },
  edges: [
    { id: "pay", from: "reader", to: "api", label: "TLS" },
    { id: "check", from: "api", to: "cache", label: "Check" },
    { id: "save", from: "api", to: "ledger", label: "Write" },
    { id: "backup", from: "api", to: "replica", label: "Reroute", color: "pink" },
    { id: "reply", from: "api", to: "reader", label: "Receipt", color: "teal", dashed: true }
  ],
  scenarios: {
    "Normal": ["pay", "check", "save", "reply"],
    "Duplicate": ["pay", { edges: ["check"], label: "Found the original receipt" }, "reply"],
    "Redis offline": ["pay", { edges: ["save"], label: "Ledger checks the key and writes once", duration: 2800 }, "reply"],
    "Failover": ["pay", "check", { edges: ["backup"], label: "New primary accepts the write" }, "reply"]
  }
}))

:::

## A private service boundary

A load balancer in the public subnet directs traffic to two private pools. Each stack represents identical replicas. The database receives writes from both pools.

::: {.component #infrastructure type="diagram" uses="diagram-architecture@1" title="Regional network and service replicas"}

const { resources, loadBalancer, pool } = await import("diagram-architecture")
diagram({
  zones: {
    region: { label: "AWS · us-east-1", icon: resources.region },
    vpc: { label: "Checkout VPC", parent: "region", icon: resources.vpc, color: "violet" },
    public: { label: "Public subnet", parent: "vpc", icon: resources.subnet },
    private: { label: "Private subnet", parent: "vpc", icon: "lock", color: "teal" }
  },
  nodes: {
    lb: loadBalancer("Ingress", { zone: "public" }),
    api: pool("Sales", 3, { zone: "private", detail: "Pods" }),
    returns: pool("Refunds", 2, { zone: "private", detail: "Pods", color: "violet" }),
    db: { label: "Ledger", detail: "MySQL", zone: "private", icon: "database" }
  },
  animate: true,
  edges: [
    { from: "lb", to: "api", step: 1 },
    { from: "lb", to: "returns", step: 1 },
    { from: "api", to: "db", step: 2 },
    { from: "returns", to: "db", step: 2 }
  ]
})

:::

## Recovering from a timeout

Choose **Retry** and step forward. A timeout sends the payment back through authorization. The heavy outline marks the current state. The double border marks a terminal state.

::: {.component #lifecycle type="diagram" uses="diagram-states@1" title="Payment state machine"}

const { stateMachine } = await import("diagram-states")
diagram(stateMachine({
  initial: "draft",
  states: {
    draft: "Ready", pending: "Authorizing",
    paid: { label: "Paid", final: true },
    retry: { label: "Waiting", color: "pink" }
  },
  transitions: {
    send: ["draft", "pending", "Submit"],
    accept: ["pending", "paid", "Approve"],
    timeout: ["pending", "retry", "Timeout"],
    resume: ["retry", "pending", "Retry"]
  },
  paths: {
    "Success": ["send", "accept"],
    "Retry": ["send", "timeout", "resume", "accept"]
  }
}))

:::

## Who owns the handoff?

The register sends the sale to Payments. The receipt goes back to the store while Payments publishes the event.

::: {.component #handoff type="diagram" uses="diagram-models@1" title="Ownership swimlanes"}

const { swimlanes } = await import("diagram-models")
diagram(swimlanes({
  lanes: {
    shop: { label: "Store", icon: "device" },
    payments: { label: "Payments", color: "teal" }
  },
  nodes: {
    pos: { lane: "shop", label: "Register", icon: "terminal" },
    api: { lane: "payments", label: "Charge", icon: "gateway", color: "teal" },
    receipt: { lane: "shop", label: "Receipt", icon: "file" },
    publish: { lane: "payments", label: "Publish", icon: "stream", color: "teal" }
  },
  animate: true,
  edges: [
    ["pos", "api"],
    { from: "api", to: "receipt", step: 2 },
    { from: "api", to: "publish", step: 2 }
  ]
}))

:::

## A sale and its attempts

The first two cards show the data relationship. The last card shows the operations on the service that reads each attempt.

::: {.component #records type="diagram" uses="diagram-models@1" title="Entity fields and service methods"}

const { modelCard, relationship } = await import("diagram-models")
diagram({
  nodes: {
    sale: modelCard("Sale", ["PK  id", "    amount", "    currency"], { color: "blue" }),
    attempt: modelCard("Attempt", ["PK  id", "FK  sale_id", "    key", "    status"]),
    policy: modelCard("RetryPolicy", ["maxAttempts"], { methods: ["canRetry()", "nextDelay()"], color: "teal" })
  },
  edges: [relationship("sale", "attempt", "1 → N"), ["attempt", "policy", "uses"]]
})

:::

## Latency at a glance

The service card draws its own SVG sparkline. The diagram still positions the card and its connections.

::: {.component #custom-card type="diagram" title="Gateway latency over the last twelve samples"}

diagram({
  nodes: {
    app: { label: "Checkout", icon: "browser" },
    gateway: {
      label: "Gateway · p95", width: 200, height: 106, color: "violet",
      draw({ group, width, height, color, ink, paper, tint, svg, rect, text, label }) {
        const samples = [15, 14, 19, 12, 18, 30, 34, 16, 12, 23, 18, 20]
        const points = samples.map((n, i) => [17 + i * 15, 90 - n]).join(" ")
        group.append(
          rect(0, 0, width, height, 14, paper, { stroke: tint(color, 45) }),
          text(16, 28, label, 14, ink, { "font-weight": 600 }),
          text(16, 49, "20 ms", 13, color),
          svg("polyline", { points, fill: "none", stroke: color, "stroke-width": 3, "stroke-linejoin": "round" })
        )
      }
    },
    db: { label: "Store", icon: "database", color: "teal" }
  },
  edges: [["app", "gateway"], ["gateway", "db"]]
})

:::

## Try the lab locally

Follow the [local HTML guide]({{demo_mount_path}}/agent-instructions/components/preview). Load [components.js]({{demo_mount_path}}/agent-tools/components.js?type=diagram&uses=diagram-architecture@1+diagram-explore@1) with the architecture and exploration modules. Put the JavaScript from the first example inside the `Coplan.run` callback. Open your page, narrow the window and try **Failover** and **Explore subsystem** again.
