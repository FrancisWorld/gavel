# Gavel

[Português (Brasil)](README.pt-BR.md)

[![ci](https://github.com/FrancisWorld/gavel/actions/workflows/ci.yml/badge.svg)](https://github.com/FrancisWorld/gavel/actions/workflows/ci.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A real-time auction platform on Elixir and Phoenix LiveView: one supervised process per auction, proxy (maximum) bidding, anti-snipe extension, reserve prices, and an append-only bid log in Postgres that the process rebuilds itself from after a crash.

## Why this is interesting

An auction is a small, ugly concurrency problem. Many people bid at the same instant, the rules are order-sensitive (who bid first wins a tie), the clock moves (a late bid extends the end), the answer must reach every screen immediately, and a crash must never lose or double a bid. Gavel solves it the OTP way:

- **One process owns one auction.** Bids are serialised by the process mailbox, so there are no locks and no read-modify-write races, and unrelated auctions never contend.
- **The database is the source of truth, the process is a cache with opinions.** A bid is written to Postgres before the in-memory state advances and before the caller gets an answer. Kill the process at any point and its supervisor restarts it; it replays the bid log through the same pure rules and arrives at the same state.
- **The rules are a pure module** (`Gavel.Auctions.Engine`): no clock, no database, no processes. That makes them property-testable and makes log replay deterministic.

```mermaid
flowchart LR
  subgraph Browser
    LV[LiveView<br/>Show / Index / New]
  end
  subgraph BEAM
    LV -- place_bid --> CTX[Gavel.Auctions]
    CTX -- GenServer.call --> SRV
    REG[(Registry<br/>id -> pid)] -.- SRV
    subgraph DynamicSupervisor
      SRV[Auctions.Server<br/>one per open auction]
    end
    SRV -- pure rules --> ENG[Engine]
    SRV -- broadcast --> PS[[PubSub]]
    PS --> LV
    PRES[Presence] --- LV
    REC[Recovery task] -- start open auctions on boot --> DynamicSupervisor
    SRV -- telemetry --> TEL[Telemetry metrics]
  end
  SRV -- "append bid + update projection (one transaction)" --> PG[(PostgreSQL<br/>auctions, bids append-only)]
  SRV -. replay on (re)start .-> PG
```

## Rules implemented

| Rule | Behaviour |
| --- | --- |
| Proxy bidding | You submit a *maximum*. The visible price is only as high as needed to stay ahead of the runner-up. A challenger above the leader's maximum leads at `min(challenger_max, leader_max + increment)`; one at or below it is outbid and pushes the price to `min(leader_max, challenger_max + increment)`. Equal maximums go to the earlier bid. |
| Raising | The leader may raise (never lower) their maximum; the price does not move. |
| Reserve | Hidden. Bidders see "reserve met / not met". Once the leader's maximum reaches the reserve the price jumps to the reserve. Closing below it ends the auction unsold. |
| Anti-snipe | A bid within `snipe_window` seconds of the end moves the end to `now + extension` (never earlier than before). |
| Money | Integer cents everywhere (Elixir, Postgres `bigint`, CHECK constraints). Floats are rejected. |
| Idempotency | Each bid form carries a key; a retry (double click, reconnect, post-crash resend) is acknowledged, never applied twice. |
| Identity | Joining creates a server-side bidder; its UUID lives in the signed session cookie. There is no client-supplied user id. Sellers cannot bid on their own auction. |

Sample, straight from the engine (starting price $10.00, reserve $30.00, increment $1.00, 2-minute anti-snipe window and extension, one hour long):

```
Ana bids max $25.00 -> leading, leader Ana, price $10.00
Ben bids max $15.00 -> outbid, leader Ana, price $16.00
Ben bids max $35.00 -> leading, leader Ben, price $30.00
Ana bids max $35.00 -> outbid, leader Ben, price $35.00
Cy bids max $90.00 -> leading, leader Cy, price $36.00, end extended to +3705s
```

## Quickstart

Docker (what I ran: build, `up --wait`, health check, create an auction, restart the app container and watch it recover):

```sh
echo "SECRET_KEY_BASE=$(openssl rand -base64 64 | tr -d '\n')" > .env
docker compose up --build        # http://localhost:4000
curl localhost:4000/health       # {"status":"ok","running_auctions":0}
```

After `docker compose restart app` the log shows `recovered 1/1 open auctions`: the open auction's process was rebuilt from Postgres and its closing timer re-armed.

Local development (Elixir 1.20, OTP 29, PostgreSQL 16):

```sh
mix setup                  # deps, database, migrations, assets
mix run priv/repo/seeds.exs
mix phx.server             # http://localhost:4000
```

Database settings come from `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD` (defaults: localhost, 5432, postgres, postgres).

## Architecture

| Module | Responsibility |
| --- | --- |
| `Gavel.Auctions.Engine` | Pure rules: bidding, anti-snipe, reserve, closing, log replay. |
| `Gavel.Auctions.Server` | The per-auction GenServer: time (closing timer), persistence ordering, fan-out. |
| `Gavel.Auctions.Store` | Appends to the log, updates the projection in one transaction, rebuilds state. |
| `Gavel.Auctions.Runtime` / `Supervisor` / `Recovery` | Registry + DynamicSupervisor (`rest_for_one`), and a boot task restarting every open auction. |
| `Gavel.Auctions` | The only API the web layer uses. |
| `Gavel.Auctions.Snapshot` / `Entry` | Public projections: never contain a maximum bid or the reserve value. |
| `GavelWeb.AuctionLive.*` | LiveViews for list, auction and "sell". Presence shows who is watching. |
| `GavelWeb.BidderAuth` | Signed-session identity, `return_to` open-redirect guard. |
| `Gavel.Auctions.Telemetry` | `[:gavel, :auction, :bid / :rejected / :closed / :rebuilt / :unrecoverable]` and a running-auctions gauge; wired into `GavelWeb.Telemetry` metrics (LiveDashboard in dev at `/dev/dashboard`). |

## Design decisions and trade-offs

- **Persist, then advance.** The server computes the new state, writes it, and only then swaps it in and replies. A failed write leaves state untouched and burns no sequence number. The cost is one Postgres round trip on the bid path.
- **Log plus projection.** `bids` is the append-only source of truth (a trigger rejects UPDATE, DELETE and TRUNCATE). `auctions.current_price/leader_id/ends_at/bid_count` are updated in the same transaction purely so listings are cheap; tests assert the projection equals a fresh replay.
- **Replay re-runs the rules** rather than trusting stored results. Stored result columns exist for audit and history reads. The trade-off: a future rule change must stay compatible with old logs, or logs need versioning. A log that cannot be replayed stops its process (and emits `unrecoverable`) instead of crash-looping and exhausting the supervisor's restart budget.
- **Gap-free log, checked twice.** A trigger requires each new bid to be `max(seq) + 1` for its auction, and replay fails loudly (the process refuses to start and emits `unrecoverable`) if a stored `seq` is not exactly the next one, instead of renumbering rows.
- **Idempotency keys are per bidder** (`auction, bidder, key` in both the engine and the unique index) and must be `[A-Za-z0-9_-]{1,64}`; anything else is `:invalid_key` and never reaches the process or the database.
- **Stale writers.** `(auction_id, seq)` is unique. If something else appended behind a process's back, the process answers `:log_conflict`, stops abnormally and is rebuilt.
- **Raising your own maximum does not move the price.** That matches common marketplace behaviour but means the price is history-dependent; the property tests model this explicitly.
- **Idempotency keys are held in process memory** (rebuilt from the log on restart) with a unique index as a backstop.
- **Single node.** Registry and Presence are local. Running several nodes would need a distributed registry; the log-conflict guard prevents corruption but does not make that work.

## Testing

`mix test --cover`: 156 tests (2 doctests, 9 StreamData properties, the rest ExUnit), about 8 s on an Apple Silicon laptop with 8 GB, total coverage 93% (engine 98%, server 95%).

- **Properties** (`engine_property_test.exs`): random bid sequences against an independent closed-form model: leader is the highest maximum (ties to the earliest), price is monotonic and never exceeds the leader's maximum, price equals the closed form when nobody raises, end time only moves later, sequence numbers are gap-free, replay reproduces the live state, a bid is accepted exactly when it reaches the advertised minimum, a sale happens only with the reserve met.
- **Real Postgres, real processes** (`server_test.exs`): 40 concurrent bidders into one gap-free log; two racers with equal maximums; the same idempotency key sent 10 times at once; killing the process mid-stream of concurrent bids with clients retrying (no lost or duplicated bid); crash recovery state equality; stale-writer conflict; unreplayable log; closing sold/unsold/no-bid; anti-snipe timer re-arming; bid in the gap between end time and close timer.
- **Database guarantees**: append-only trigger, constraints, foreign keys.
- **Web**: LiveView tests for live updates between sessions, outbid notice, presence, double submit, forged events; controller tests for identity (forged cookie, bogus ids, request parameters, open redirect, session rotation).

## Limitations

- Single node only; no persistence of presence.
- Bids are not binding and no payments exist. Bidders have a display name, no passwords or email (identity is per browser session).
- No admin, cancellation, or seller edit flows. Auctions cannot be longer than 7 days.
- No load or latency benchmarks were run.
- The browser UI was verified through LiveView tests and HTTP requests; I did not run a cross-browser or screen-reader audit. The design uses semantic landmarks, labelled inputs, `aria-live` regions, a skip link, visible focus and reduced-motion support.

## License

MIT, see [LICENSE](LICENSE).

---

Built by [Chico Oliveira](https://github.com/FrancisWorld)
