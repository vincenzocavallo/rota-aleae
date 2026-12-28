# Sepolia with Chainlink VRF v2.5

Run these commands from the contract repository root. Only test ETH is supported. Never use a production wallet.

## 1. Prepare the environment

Copy the template with `cp -n .env.example .env`. The default public RPC requires no API key. Replace `SEPOLIA_RPC_URL` locally to use another provider. Keep credentials outside Git. The first test uses a throwaway subscription on an isolated fork. The second requires a configured subscription and simulates registration as its recorded owner. Neither test sends a transaction to Sepolia.

```sh
forge test --match-path 'tests/fork/*' -vv
```

For a new deployment, create a [VRF v2.5 subscription](https://vrf.chain.link/) on Ethereum Sepolia using a dedicated test account. Fund it with Sepolia ETH and set `VRF_SUBSCRIPTION_ID` in the local `.env` to its decimal ID. Fund the same account with Sepolia ETH for gas. Import it into an encrypted keystore only once.

## 2. Simulate the deployment

The script checks the subscription owner and a native subscription balance of at least 0.31 Sepolia ETH, deploys the vault, enables the wheel and registers the adapter as a consumer. These are separate transactions. Verify chain ID 11155111 and run a simulation first.

```sh
unset ETH_RPC_URL
set -a
source .env
set +a
cast chain-id --rpc-url sepolia
# Only for first-time setup, if this alias does not exist:
# cast wallet import "$SEPOLIA_ACCOUNT" --interactive
ACCOUNT=$(cast wallet address --account "$SEPOLIA_ACCOUNT")
forge script scripts/DeployRotaVault.s.sol:DeployRotaVault \
  --rpc-url sepolia --account "$SEPOLIA_ACCOUNT" --sender "$ACCOUNT"
```

## 3. Deploy and verify

Confirm that the sender is the intended permanent admin and subscription owner, and that the network is Ethereum Sepolia. The vault admin address is permanent. While paused, the admin can withdraw free liquidity. Check the coordinator and gas lane against the [supported networks](https://docs.chain.link/vrf/v2-5/supported-networks).

After reviewing the simulation, repeat the script command with `--broadcast` for Sepolia only. Set `VAULT` to the new vault address and verify that the subscription lists the address printed below.

```sh
cast code "$VAULT" --rpc-url sepolia
cast call "$VAULT" 'admin()(address)' --rpc-url sepolia
cast call "$VAULT" 'token()(address)' --rpc-url sepolia
WHEEL=$(cast call "$VAULT" 'wheel()(address)' --rpc-url sepolia)
CONSUMER=$(cast call "$WHEEL" 'provider()(address)' --rpc-url sepolia)
echo "$CONSUMER"
cast call "$WHEEL" 'vault()(address)' --rpc-url sepolia
cast call "$CONSUMER" 's_vrfCoordinator()(address)' --rpc-url sepolia
cast call "$CONSUMER" 'subscriptionId()(uint256)' --rpc-url sepolia
```

Confirm the consumer appears in the subscription dashboard. Keep a record of the chain ID, commit, compiler settings, addresses, transaction hashes and deployment block. Verify the vault, token, wheel and adapter sources on Sepolia Etherscan using the exact build settings and constructor arguments. The script does not automatically publish sources.

If one transaction fails, inspect the receipts before rerunning anything. A deployed vault can exist without a wheel. A wheel can exist before its adapter is registered. If the wheel is already set, do not attempt to enable it again. Register the existing adapter if registration alone failed. Neither the wheel nor the subscription ID can be replaced through the vault.

## 4. Validate a live round

Always use the vault that recorded the spin for claims and refunds. Before enabling the frontend, run `forge test --hardfork amsterdam --isolate --match-path 'tests/fork/*' -vvvv`. Confirm that `callbackGasLimit()` on the adapter matches the coordinator maximum. The admin may update the registered gas lane and positive subscription threshold in wei via `configureBilling(bytes32,uint96)` on the adapter. This affects future requests only. Check the [billing model](https://docs.chain.link/vrf/v2-5/billing) before changing settings.

After wheel registration the admin must call `fillRefundPool()` with Sepolia ETH. The script leaves this fund empty. For example, 1 ETH covers ten simultaneous unanswered spins. Reserved funds stay in the vault until timely receipt or refund. Check `refundPool() - reservedRefunds()` before inviting players.

Run `testOracle()` on the vault as admin. Match the adapter's `ProbeRequested` and `ProbeAnswered` by ID and verify the timely flag. This diagnostic costs subscription funds. A request receipt alone does not demonstrate delivery.

Fund the prize pool with `fill()` from the admin account. Confirm `availablePool()` covers the intended demo. The script does not fund this pool. Separately check the subscription balance and the player's gas balance.

Use the same deposit, approval and spin calls as on Anvil, replacing the local RPC and unlocked account with the Sepolia RPC and a test keystore. Never call the mock on Sepolia. Match the wheel spin ID to the VRF request ID in the adapter's `Requested` event. Wait for `SpinSettled` before reading the new credit. A `DeliveryDeferred` event permits anyone to call `deliver(requestId)` with the VRF ID to settle the stored result. This cannot generate a new word.

Keep the subscription funded independently of `fill()`. Meeting the minimum does not guarantee timely fulfillment. See the [architecture](ARCHITECTURE.md#transaction-and-oracle-recovery) for failure handling.

Record the request and settlement blocks, callback success, gas consumption and actual subscription charge. Check a positive claim against the player's outstanding credit and the pool. A zero award is a completed spin. A missing callback is unresolved. Monitor subscription runway, pending request age, deferred deliveries, pool liquidity and outstanding debt.

Check `paused()` on the vault and compare `subscriptionBalance()` with `minSubscriptionBalance()` on the adapter before play. If the balance is low, top up the subscription. Also check refund coverage and `isOracleHealthy()` on the vault. Three unanswered spins aged ten minutes block new spins. If timely callbacks do not restore availability, call `testOracle()` during the block and wait for a fresh response within ten minutes. Retry an unanswered probe only after ten minutes. If the coordinator read fails, resolve that error before retrying.

The admin can call `stop()` to suspend purchases and new spins, then `resume()` to reopen them. Continue monitoring callbacks and stored results throughout a pause. Claims and refunds remain available. While paused, `withdrawAll()` sends all uncommitted ETH to the admin, including fees. See [paused withdrawals](ARCHITECTURE.md#paused-withdrawals) for the retained balances. Recheck both pools before resuming.

For an unanswered spin compare the current block timestamp with `refundDeadline(spinId)`. At or after a nonzero deadline the original pending player can call `claimRefund(spinId)`. A late word is discarded regardless of refund collection. A timely deferred result has a zero deadline and must use `deliver(requestId)`. Review the [selective delay risk and accounting](ARCHITECTURE.md#sepolia-refunds-and-outage-recovery).
