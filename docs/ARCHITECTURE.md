# Rota Aleae architecture

## Deployment and authority

The [deployment script](../scripts/DeployRotaVault.s.sol) accepts chain IDs 31337 and 11155111. This restriction applies to the script. The vault allows one wheel. Chain ID 31337 accepts a local provider. On 11155111 the vault creates the Sepolia VRF adapter itself.

| Actor | Authority |
| --- | --- |
| Player | Buy or transfer whole credits, approve the wheel, spin and claim personal ETH credits |
| Vault | Deploy the token, mint credits and burn one credit against a wheel allowance |
| Immutable admin | Enable the wheel once, pause or resume play, configure VRF billing, fund pools, collect fees and withdraw free ETH while paused |
| Registered wheel | Open spins and credit fixed prizes through the vault |
| Sepolia subscription owner | Fund the subscription and register the adapter as a consumer |
| Mock operator | Choose the result and delivery order of local requests |

The script sender is the vault admin and either the local mock operator or the Sepolia subscription owner. The vault creates its own token. ALEA cannot be redeemed for ETH.

## Contracts and trust boundaries

The deployer creates `RotaVault`, which deploys `AleaToken`. Registering the wheel also fixes its provider. The deployment script creates the mock only on Anvil. On Sepolia the vault deploys its own adapter, and the subscription owner registers it with Chainlink. The contracts have no upgrade proxy or admin transfer function.

The vault starts active. Only the immutable admin can call `stop()` or `resume()`. OpenZeppelin Pausable exposes `paused()` and emits `Paused` and `Unpaused`. `deposit()` and `openSpin()` require active play. `withdrawAll()` requires a pause. ALEA transfers and approvals, callbacks, settlement, `deliver()`, claims, fee withdrawals and pool fills remain available during a pause. A pause never cancels or refunds pending spins.

| Read or event | Interpretation |
| --- | --- |
| `token.allowance(player, wheel)` | Remaining authorized credits. A finite authorization falls by one on each successful spin request. |
| `pendingPlayer(spinId)` | A nonzero address identifies the player awaiting settlement or eligible for an expired spin refund. Zero includes settled, refunded and unknown IDs. |
| `Requested(requestId, spinId)` on the adapter | Links the coordinator ID to the game ID. Use the coordinator ID for `deliver`. |
| `SpinSettled(spinId, player, sector, prize)` | The wheel reports the credited prize in wei. No payment is made at this step. |
| `Claimed(player, amount)` | Amount paid by a successful claim. Use the remaining balance to detect partial payment. |

The local mock emits a separate single-argument `Requested` event carrying the spin ID.

## Accounting

The vault uses integer wei. A purchase requires at least 0.1 ETH. Each whole 0.1 ETH buys one transferable ALEA with zero decimals. Each ticket contributes a fixed 0.01 ETH to admin fees and 0.09 ETH to the prize pool. Players can buy credits before wheel registration. After minting, deposit refunds any remainder directly to the caller in the same transaction. The deposit uses a reentrancy guard. A rejected refund reverts the entire purchase, including minting and fee accrual. Exact purchases skip the external payment.

| Operation | Available pool | Admin fees | Immediate refund |
| --- | ---: | ---: | ---: |
| Deposit 0.13 ETH | +0.09 | +0.01 | +0.03 |
| Deposit 0.28 ETH | +0.18 | +0.02 | +0.08 |
| Admin fills 3 ETH | +3.00 | 0 | 0 |

### Paused withdrawals

`withdrawAll()` transfers free ETH to the immutable admin only while paused. It includes all fees, forced ETH, the unreserved refund balance and the free prize balance. The prize balance retained is the smaller of the funded pool and `totalClaimable + openSpins × 1 ETH`. Open spins include deferred results and expired spins awaiting refund. Settlement or refund decrements the counter exactly once. This conservative rule may retain a jackpot until an expired refund is collected. Reserved refunds remain separately funded. If no spins or unpaid winnings are outstanding, the withdrawal empties the vault. Unplayed ALEA are transferable tickets without redemption rights and do not reserve ETH. A failed transfer reverts the entire withdrawal. The Chainlink subscription is external.

## Credits and payments

The funded ledger satisfies `availablePool + adminFees + refundPool <= address(vault).balance`. Forced ETH can create an unallocated surplus. Outstanding winnings are a separate liability. The sum of all `claimableBalance` entries equals `totalClaimable` and may exceed the pool.

The 1 ETH cap applies per spin. Accumulated winnings can exceed it. Each claim pays the smaller of the player's accumulated winnings and the current pool. The vault deducts the payment from the player, total outstanding winnings and pool before sending ETH. A failed transfer rolls back all three changes. Claims with no winnings revert with `NothingToClaim`. A positive credit against an empty pool reverts with `EmptyPool`. Both claims and deposits use a reentrancy guard. Admin fees remain separate.

Claims compete in execution order. With 3 ETH of initial funding and five ticket purchases, five jackpots create 5 ETH of credits against 3.45 ETH of prize liquidity. Three claims receive 1 ETH each, the fourth receives 0.45 ETH and the fifth reverts. The remaining credits are 0.55 and 1 ETH. New sales or admin fills add liquidity. Players must claim again and have no guaranteed priority.

## Spin lifecycle

The player can approve several tickets in one transaction. Each call to `spin()` consumes exactly one. The diagram follows a successful spin with a positive prize and a funded claim.

```mermaid
sequenceDiagram
    actor P as Player
    participant T as AleaToken
    participant W as RotaWheel
    participant V as RotaVault
    participant R as Randomness provider
    P->>V: deposit() with 0.1 ETH
    V->>T: mint(player, 1)
    P->>T: approve(wheel, 1)
    P->>W: spin()
    W->>V: openSpin(id, player)
    V->>T: burnForSpin(player, wheel)
    W->>R: request(id)
    Note over W,R: SpinRequested confirms a pending spin
    R->>W: fulfill(id, word)
    W->>V: settle(id, prize)
    Note over W,V: SpinSettled confirms the award
    P->>V: claim()
    V-->>P: Pay up to the available pool
```

The provider is `MockRandomness` on Anvil or `SepoliaVRF` on Sepolia. The wheel emits the same events in both environments.

### Settlement rules

1. Approve the wheel for at least one ALEA and call `spin()`. The vault records `pendingPlayer(id)` and burns one approved credit regardless of prize liquidity, subject to Sepolia refund coverage. A failed provider request reverts the entire spin.
2. Only the provider may deliver a result. The wheel maps the word to a fixed prize. The vault checks the 10x cap, removes the pending entry and credits the full amount once. Requests may settle out of order.
3. Read `claimableBalance(player)` for total winnings and `availablePool()` for shared liquidity. Neither reading guarantees execution order. The player calls `claim()` to collect.

## Sepolia randomness

The [adapter](../contracts/SepoliaVRF.sol) inherits VRFConsumerBaseV2Plus from [Chainlink Contracts 1.4.0](../lib/chainlink-contracts/README.md). It uses the [Sepolia coordinator and 500 gwei lane](https://docs.chain.link/vrf/v2-5/supported-networks), at least three confirmations and one word. It honors any higher coordinator minimum and reads the maximum callback gas from the current coordinator’s `s_config()` for every request, including probes. Subscription billing uses native Sepolia ETH. The consumer owner is the vault, which exposes no coordinator override. The coordinator retains its upstream migration capability.

The deployment script requires an initial 0.31 Sepolia ETH. Each new request checks the adapter’s current `minSubscriptionBalance()`. The adapter reads the native field of the current coordinator's `getSubscription()` via `subscriptionBalance()`. LINK does not count. A failed read or insufficient balance reverts the entire spin, restoring the ticket, allowance and spin counter. Purchases remain available unless manually paused. A top-up takes effect on the next request and cannot clear a manual pause. Anvil uses no subscription.

The admin can call `configureBilling(lane, minimum)` on the adapter for future requests. The lane must be registered in `s_provingKeys` both when configured and on every request. A retired lane blocks requests until the admin selects an active one. The minimum balance must be positive. The initial lane allows up to 500 gwei. The minimum is an operational threshold. It does not cover every possible gas price or reserve funds for concurrent requests. Monitor actual charges and adjust the threshold when conditions change. A larger requested limit increases the potential cost and funding requirement. The coordinator must support these Sepolia getters.

The adapter initializes result storage while requesting randomness. This moves storage costs to the initiating transaction. The waiting state hides the placeholder word. Only a ready result can be delivered, including a valid zero. After recording the word, the adapter offers four fifths of the remaining gas to an isolated delivery call. The remainder protects the deferred delivery path. A separate `deliver()` uses the caller’s transaction budget. Exhaustion before storage completes can still require the timeout refund.

Only the registered wheel may request a word. The adapter associates each coordinator request ID with one spin ID, so responses may arrive out of order. The base consumer authenticates the coordinator. The callback stores the first word and attempts settlement with a bounded gas budget. If game execution reverts, the stored word remains available through `deliver(requestId)`. A successful delivery clears the request. Replays, unknown IDs and malformed responses cannot overwrite a recorded result.

### Sepolia refunds and outage recovery

The admin funds a dedicated vault balance with `fillRefundPool()` after Sepolia wheel registration. No fees or prize funds are diverted. Only the unreserved portion is available for paused admin withdrawals. Each accepted spin reserves 0.1 ETH. The free balance is `refundPool() - reservedRefunds()`. A failed spin rolls back the reservation, ticket burn and allowance change. Purchases remain possible during an automatic spin block. Anvil keeps its mock behavior without reservations or expiry.

The first authenticated single-word callback must reach the adapter **before** the spin block timestamp plus 24 hours. Timely receipt releases the reservation and clears the deadline before trying settlement. If delivery fails, the stored word remains valid indefinitely through `deliver(requestId)`. At or after the deadline the adapter ignores any late outcome, including a jackpot, even if the player has yet to claim. The original player can call `claimRefund(spinId)` once, including while paused. A rejected ETH transfer restores the claim. Expiry requires no keeper. Payment requires a transaction and has no time limit.

For refund eligibility require a nonzero `pendingPlayer(id)`, a nonzero `refundDeadline(id)` and a block timestamp at least equal to that deadline. A historical deadline can remain after payment. Expiry cannot be overridden. The Coordinator request is never cancelled or repeated and may still incur charges. This testnet design discards late randomness against [Chainlink guidance](https://docs.chain.link/vrf/v2-5/security). Selective delays around the cutoff could bias outcomes. The 88% model describes uniform settled outcomes and excludes timeout refunds.

[OracleGuard](../contracts/OracleGuard.sol) maintains an ordered doubly linked list for the current monitoring period. Checking the third oldest entry and removing an arbitrary timely response both take constant time. Three unanswered spins each at least ten minutes old block new spins. Timely responses can bring this count below three. Expiry, late callbacks and refunds do not prove recovery. The signal reflects observed delays only. It cannot certify service availability.

The admin can call `testOracle()` even while paused or blocked. It uses the same subscription and minimum balance, costs VRF fees, and consumes no ALEA or refund capacity. A probe cannot settle a spin. Only the current probe answered in under ten minutes can reset monitoring, and only if requested during a block that remains active. A timed-out probe may be replaced. A reset excludes previous IDs from the delay check while preserving their prizes, deadlines and reserves. Neither probes nor normal responses clear a manual pause.

## Transaction and oracle recovery

Keep the chain ID, vault, player, transaction hash, wheel spin ID and VRF request ID together. The two IDs have different meanings. Read events from the expected contracts on the correct network.

| Observation | Meaning and action |
| --- | --- |
| Wallet rejects the signature | No hash was issued by the wallet. Verify wallet activity before retrying if the RPC response was lost. |
| Hash known, no receipt | Check the wallet, network, pending nonce and fees. A missing hash on a single node does not prove a dropped transaction. Track a replacement by sender and nonce. Never automatically repeat a purchase or spin. |
| Receipt failed | The transaction rolled back, including the burn and allowance change for a rejected request. Gas may still be charged. |
| SpinRequested and Requested, no result | Check the coordinator, the subscription's native balance and callback status. Check the vault refund deadline and player. Do not reroll. |
| DeliveryDeferred and requests(requestId).ready is true | Anyone can call deliver(requestId) with the VRF request ID. Retry only the stored word. |
| No stored word and no SpinSettled | Check the original request and callback receipt. A reverted callback cannot be recovered with deliver. After expiry the original player can call claimRefund with the wheel spin ID. |
| SpinSettled with zero prize | The spin completed. Zero is a valid result. No claim is due for that spin. |
| Claim awaiting confirmation or reverted | Check the receipt and claimableBalance before retrying. No new spin is needed. A partial payment leaves the remainder credited until liquidity returns. |

VRF supplies a random word. Ticket prices and payouts do not read an ETH/USD price feed. Native billing uses Sepolia ETH from the subscription, separate from player gas and vault liquidity. A missing cost estimate is not a zero fee. Verify network, gas conditions, registered consumer and subscription funding before continuing. Meeting the threshold at deployment does not guarantee fulfillment. Fund the existing subscription if needed and monitor the original request. The fork tests cover request acceptance, simulated coordinator callbacks and refunds. A live oracle callback and actual billing still require separate validation.

References: [Chainlink billing](https://docs.chain.link/vrf/v2-5/billing) and [callback guidance](https://docs.chain.link/vrf/v2-5/security).

## Prize distribution and expected return

The wheel maps 1,000 possible slots to eleven sectors numbered 0 through 10. Several sectors share a prize. The slot ranges determine the odds.

| Word modulo 1000 | Gross prize in ETH | Probability | Sectors |
| --- | ---: | ---: | --- |
| 0–569 | 0 | 57% | 0, 2, 4, 6, 8 |
| 570–994 | 0.2 | 42.5% | 1, 5, 9 |
| 995–998 | 0.5 | 0.4% | 3, 7 |
| 999 | 1 | 0.1% | 10 |

Gross prizes exceed the ticket price on 43% of spins. Gas and oracle charges are excluded from RTP.

On Anvil the mock operator selects the word and may withhold a result indefinitely. Under uniform slots the theoretical mean credit is 0.088 ETH per ticket (88% gross return). Each ticket funds the pool with 0.09 ETH, leaving an expected surplus of 0.002 ETH per spin. Short runs of high prizes can still exhaust the pool. The admin can refill the pool separately. Admin fees do not automatically fund the VRF subscription. Run `python3 scripts/simulate.py` to check the model independently. Actual payments depend on liquidity.

[Wheel tests](../tests/unit/RotaWheel.t.sol) cover all slots, concurrent jackpots, repeated claims, failed payments and empty-pool spins. [Vault invariants](../tests/invariant/RotaVaultInvariant.t.sol) interleave purchases, refunds, spins, asynchronous results, partial claims, fee withdrawals, refills and unsolicited ETH for ten wallets. The reference ledger compares each player’s credit, total debt, supply, fees, pool and contract balance after every action.

## Local verification and deployment scope

Run `forge coverage --no-match-path 'tests/fork/*' --exclude-tests --report summary` for local coverage including the deployment script. Foundry v1.11.0 omits RotaVault from this report. The aggregate percentage excludes the vault. For the full suite run `forge test -vv`. With a Sepolia RPC, the first fork test creates and funds a temporary subscription, simulates deployment, registers the adapter and requests a spin. With a configured subscription ID, the second fork test simulates deployment and registration as the recorded owner, checks the native balance and requests a diagnostic probe and a player spin, then simulates expiry and refund. The temporary subscription test also simulates the original spin word and all three prize tiers using the coordinator address. Each positive award is claimed on its own isolated snapshot. Run `forge test --hardfork amsterdam --isolate --match-path 'tests/fork/*' -vvvv` to inspect gas. These tests use isolated state and do not verify keystore access, live callback delivery or actual billing.

Review Forge warnings on every build. The vault divides by the ticket price before multiplying because it sells whole tickets and refunds change. Its payment paths update the ledger before sending ETH and use the shared reentrancy guard. The minted token is deployed by the vault. Event-order warnings concern wheel creation, spin and settlement calls, and VRF request and delivery calls. Match events by emitting address and ID, never by position alone. Recheck these assumptions if external dependencies change.
