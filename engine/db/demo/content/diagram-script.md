## Two workers, one seat

Both workers see an empty seat at version 7. Only one reservation can commit against that version. Switch the winner, then step back and forth. Watch the seat record change while the losing worker still has the old value.

::: {.component #seat-race type="diagram" uses="diagram-script@1" title="Two workers race to reserve the last seat"}

const { sequence } = await import("diagram-script")
diagram({
  choices: { Winner: ["Web", "Kiosk"] },
  build({ Winner }) {
    const other = Winner === "Web" ? "Kiosk" : "Web"
    return sequence(`
      Web -> Seat: Read | Web=Free · v7
      + Kiosk -> Seat: Read | Kiosk=Free · v7
      > Both requests pass the availability check.
      ${Winner} -> Seat: Reserve | Seat=Held · v8 | ${Winner}=Held · v8
      > ${Winner} commits first. The stored version advances.
      ${other} -> Seat: Stale write
      > ${other} still expects v7. The store rejects the write.
      Seat --> ${other}: Refresh | ${other}=Held · v8
      > The retry sees the reservation and stops.
    `, { fit: true, nodes: { Web: {icon:"browser"}, Seat: {icon:"database", value:"Free · v7"}, Kiosk: {icon:"terminal"} } })
  }
})

:::

### The short version

The player above uses this complete four-step script. Everything after a vertical bar updates a card. A plus sign joins the preceding step.

```javascript
const { sequence } = await import("diagram-script")
diagram(sequence(`
  Web -> Seat: Read | Web=Free · v7
  + Kiosk -> Seat: Read | Kiosk=Free · v7
  Web -> Seat: Reserve | Seat=Held · v8 | Web=Held · v8
  Kiosk -> Seat: Stale write
  Seat --> Kiosk: Refresh | Kiosk=Held · v8
`, { nodes: { Web: {}, Seat: {value:"Free · v7"}, Kiosk: {} } }))
```

## Who gets a receipt?

Pick a channel and a delivery policy. Only confirmed addresses can receive email. The register can always display a receipt.

::: {.component #delivery-policy type="diagram" uses="diagram-script@1" title="Delivery policy by channel and account status"}

const { flow } = await import("diagram-script")
diagram({
  choices: { Channel: ["Email", "Register"], Address: ["Unverified", "Verified"] },
  build({ Channel, Address }) {
    const hold = Channel === "Email" && Address === "Unverified"
    return flow(`Receipt -> ${Channel} -> Result`, {
      fit: true,
      nodes: {
        Receipt: { icon:"file" },
        [Channel]: { icon: Channel === "Email" ? "mail" : "terminal" },
        Result: { label:hold ? "Hold" : "Deliver", color:hold ? "pink" : "teal",
          detail:hold ? "Verify address" : "Allowed", icon:hold ? "lock" : "shield" }
      }
    })
  }
})

:::

## What happens after a timeout?

A failed attempt returns to the queue. The retry path uses the same dispatch and confirmation transitions as the first attempt.

::: {.component #job-paths type="diagram" uses="diagram-script@1 diagram-states@1" title="Job completion with an optional retry"}

const { walks } = await import("diagram-script")
const { stateMachine } = await import("diagram-states")
diagram(stateMachine(walks({
  First: "Queued -> Running -> Done",
  Retry: "Queued -> Running -> Queued -> Running -> Done"
}, { states: { Done: { final:true } }, fit:true })))

:::

## Inside the event bus

The receipt service publishes once. Consumers do their work independently. Select **Events** and open its subsystem to see the broker acknowledge a durable write.

::: {.component #event-detail type="diagram" uses="diagram-script@1 diagram-explore@1" title="Event bus with a nested write sequence"}

const { radial, sequence } = await import("diagram-script")
const { explore } = await import("diagram-explore")
diagram(explore(radial(`
  Receipt -> Events
  Events -> Mail
  + Events -> Archive
  + Events -> Metrics
`, {
  animate:true, fit:true,
  nodes: {
    Events: { icon:"stream", inspect:"Publish once, then deliver to three subscribers.",
      subsystem: sequence("Broker -> Log: Append\nLog --> Broker: Durable", {fit:true}) },
    Receipt: {icon:"file"}, Mail: {icon:"mail"}, Archive: {icon:"storage"}, Metrics: {icon:"metrics"}
  }
})))

:::

See the [short syntax guide]({{demo_mount_path}}/agent-instructions/diagrams/script) for parallel messages, live values and reusable choices. Use the [local HTML guide]({{demo_mount_path}}/agent-instructions/components/preview) to run the JavaScript from the seat race in your own browser.
