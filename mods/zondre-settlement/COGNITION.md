# Settlement cognition (0.11.0 / bundle 0.1.14)

Opt-in through the existing server-startup `SmartNPCEnabled` setting. No per-player
or per-NPC switch. No new assets, dependencies or generated dialogue. Laya chooses
only from validated server actions; it cannot execute code or invent supplies.

## Four extensions

- Road dilemmas: existing A/B choices are contextual model requests after the owner
  response window (or immediately when no owner is online). Human replies cancel
  pending inference first. Timeout/uncertainty uses the original trait-based choice.
  The runner knows departure stock, not telepathically current settlement inventory.
- Social behavior: support a close isolated resident, attempt reconciliation with
  a rival (possible refusal), keep physical distance, or ask a friend for help.
  Effects require an actual server-validated meeting and generation, floor, elapsed
  time and proximity checks. Requests share a need, not ownership of another NPC.
  Existing Bonds and Memories are reused. Six game-hour social cooldown.
- Persistent intentions: care for an injured close resident (at most one safe medical
  supply run, then actual treatment and outcome check); fortify selected windows,
  then patrol. Goals survive startup, but old physical tasks do not. Player commands,
  task failure and a 48 game-hour deadline terminate goals; deferral lasts one hour.
  Autonomous runs are one-off, 80..450 tiles, estimated risk <=20%, health >=75%,
  energy >=60%, no settlement raid; these bounds do not guarantee a risk-free trip.
- Evidence-aware knowledge: hearsay, firsthand observation and another NPC's report
  are distinct. Truth is learned only at actual arrival. Hidden `real`, spy and den
  fields are never copied to personal beliefs/model state. Source trust changes
  once per observation. Nearby residents hear reports; away residents do not.
  Only heard cache rumors can be autonomously verified; hostile dens are not
  autonomous targets. Verification claims prevent duplicate dispatch. Warnings
  label uncertainty, never conjure a confirmed fact. Memory capped at 12 reports,
  source trust capped at 8; expired knowledge is removed.

## Deployment

Publish the new `dist/ZondreExtra.zip` to existing Workshop item 3812237939 first.
Update server/client Workshop together; do not hot-patch unpublished Lua with
checksums enabled. The private `services/laya-bridge` worker must also be updated:
it now accepts `settlement_story` requests and uses the extended decision instructions.
It is deliberately excluded from Workshop, as are its credentials and configuration.
With smart mode disabled, the original settlement/road behavior remains in control.

Automated tests are not a claim of live multiplayer verification; test physical
meetings, road waits and return-from-run transitions on a loaded client after rollout.
