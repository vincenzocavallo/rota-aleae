# Rota Aleae

![Solidity 0.8.20](https://img.shields.io/badge/Solidity-0.8.20-364153)
![Ethereum Sepolia](https://img.shields.io/badge/Ethereum-Sepolia-5266C7)
![Chainlink VRF v2.5](https://img.shields.io/badge/Chainlink-VRF%20v2.5-2454CB)
![ERC-20 ALEA](https://img.shields.io/badge/ERC--20-ALEA-167D65)

This repository contains the Solidity smart contracts, deployment scripts and Foundry test suite for Rota Aleae.

[Sepolia contracts](#sepolia-contracts) · [Documentation](#documentation) · [Project structure](#project-structure) · [Docker](#local-blockchain-with-docker) · [Native setup](#setup) · [Tests](#tests) · [Deployment](#deployment) · [Contract usage](#contract-usage)

## What is Rota Aleae?

Rota Aleae is a prize wheel for Ethereum test networks. Players buy transferable ERC-20 tickets for 0.1 ETH each. Each ticket contributes 0.09 ETH to the prize pool and 0.01 ETH to admin fees. Each spin burns one ALEA and requests a random word. On Sepolia, Chainlink VRF v2.5 supplies the word. The wheel maps it to a prize between 0 and 1 ETH.

The theoretical return is 88% in credited prizes. For every 100 spins, tickets contribute 9 ETH to the pool and expected prizes total 8.8 ETH. Actual prizes can exceed available liquidity.

The vault credits winnings when the result arrives. Players can collect multiple awards in one claim. If the pool cannot cover a claim, the vault pays what it can and keeps the remaining balance on record.

## Sepolia contracts

Ethereum Sepolia (chain ID 11155111) · [Deployment source](https://github.com/vincenzocavallo/rota-aleae/tree/fbecbf8e565bd1cbe53f5bd105f73738e67d6638)

| Contract | Verified source on Sepolia Etherscan |
| --- | --- |
| RotaVault | [`0x961c8AFa5668439fda46f38B1A1Cd490c29EC628`](https://sepolia.etherscan.io/address/0x961c8AFa5668439fda46f38B1A1Cd490c29EC628#code) |
| AleaToken | [`0x03910a61e915d35B6df3cF1B47606AEE598783dF`](https://sepolia.etherscan.io/address/0x03910a61e915d35B6df3cF1B47606AEE598783dF#code) |
| SepoliaVRF | [`0x2490b14D52bbcA20Fe7e7FAE237F6Aa66d51Eb6E`](https://sepolia.etherscan.io/address/0x2490b14D52bbcA20Fe7e7FAE237F6Aa66d51Eb6E#code) |
| RotaWheel | [`0x158DD0E1950c24AC96bCA05D2367bF1305d95b66`](https://sepolia.etherscan.io/address/0x158DD0E1950c24AC96bCA05D2367bF1305d95b66#code) |

To index spins and refunds, start at [wheel registration in block 12,433,370](https://sepolia.etherscan.io/tx/0xeabb6b9bd6a86b0d96f58385556938696169617326d258971a727a707da0c693). Read spin events from RotaWheel and refund events from RotaVault.

## Documentation

- [Architecture and permissions](docs/ARCHITECTURE.md#deployment-and-authority)
- [Spin lifecycle and contract interactions](docs/ARCHITECTURE.md#spin-lifecycle)
- [Prize distribution and expected return](docs/ARCHITECTURE.md#prize-distribution-and-expected-return)
- [Accounting and partial claims](docs/ARCHITECTURE.md#accounting)
- [Pending transactions and oracle recovery](docs/ARCHITECTURE.md#transaction-and-oracle-recovery)

## Project structure

| Directory | Contents |
| --- | --- |
| [contracts/](contracts/) | Solidity contracts, network constants and local mocks |
| [scripts/](scripts/) | Foundry deployment script and Python payout simulation |
| [tests/](tests/) | Unit, fuzz, invariant and Sepolia fork tests |
| [docs/](docs/) | Architecture and deployment guides for Anvil and Sepolia |
| [lib/](lib/) | forge-std and OpenZeppelin submodules and Chainlink VRF sources |

## Core contracts

| Component | Responsibility |
| --- | --- |
| [AleaToken](contracts/AleaToken.sol) | Tracks whole ALEA credits and spends the player's allowance for each spin |
| [RotaVault](contracts/RotaVault.sol) | Issues credits, holds ETH, records winnings and pays claims |
| [RotaWheel](contracts/RotaWheel.sol) | Requests outcomes and maps them to fixed prizes |
| [SepoliaVRF](contracts/SepoliaVRF.sol) | Requests one random word per spin and delivers it to the wheel |

## Getting started

### Local blockchain with Docker

Use this option to connect your own frontend or RPC client to a fresh Anvil blockchain. You need Git and Docker with Compose v2 supporting `up --wait`. The first run downloads Foundry and the Solidity compiler. No local Foundry installation, wallet, `.env` or Sepolia subscription is required.

From the repository root, with Docker running and port 8545 free, run:

```sh
git submodule update --init --recursive
docker compose up --wait
docker compose logs anvil
```

Wait for `Rota Aleae ready` in the logs. The preceding JSON lists all four deployed addresses. Connect to `http://127.0.0.1:8545` with chain ID `31337` and currency symbol `ETH`. The node exposes unlocked disposable accounts. Keep it local and use test funds only.

To export the addresses and ABI arrays for your client, run:

```sh
mkdir -p local-contracts
docker compose cp anvil:/tmp/local-contracts/. ./local-contracts/
```

The ignored `local-contracts/` directory contains `addresses.json` and one ABI file per contract (`RotaVault.json`, `AleaToken.json`, `RotaWheel.json`, `MockRandomness.json`). Refresh these files after redeploying.

**Local spins need manual settlement.** The first Anvil account is the mock operator. After a player spins, use the spin ID from `SpinRequested` and the mock address from the logs. For example, to settle the first pending spin as a jackpot on a fresh chain, replace the placeholder and run:

```sh
docker compose exec anvil cast send 0xREPLACE_WITH_MOCK_ADDRESS \
  'fulfill(uint256,uint256)' 1 999 --rpc-url http://127.0.0.1:8545 \
  --from 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 --unlocked
```

See the [Anvil walkthrough](docs/ANVIL.md) for purchase, approval, spin and claim examples. Docker already starts the node and deploys the contracts. To run Cast inside the container, prefix each `cast` command with `docker compose exec -T anvil`.

Run `docker compose down` to stop and remove the container. Every restart creates a fresh chain and discards previous game state. If startup fails, check `docker compose logs anvil`, the submodules and port 8545.

### Native requirements

- Git with submodule support
- Foundry with Forge, Cast and Anvil. The [CI workflow](.github/workflows/ci.yml) uses v1.11.0.
- Python 3 only for the optional payout simulation

### Setup

After cloning the repository, run these commands from its root.

```sh
git submodule update --init --recursive
forge build
```

The project uses Solidity 0.8.20 with the optimizer enabled for 200 runs. Git submodules pin OpenZeppelin Contracts v5.0.2 and forge-std v1.18.0. The required [Chainlink sources](lib/chainlink-contracts/README.md) are included in the repository.

Local tests require no wallet, running node or `.env` file. Once the dependencies and compiler are installed, they work offline.

## Tests

### Local tests

Run the same formatting and test checks as CI.

```sh
forge fmt --check
forge build
forge test --no-match-path 'tests/fork/*' -vv
forge test --hardfork amsterdam --isolate --match-contract SepoliaVRFTest -vv
```

### Test suites

| Suite | Coverage | Run separately |
| --- | --- | --- |
| [Unit and fuzz](tests/unit/) | Purchases, allowances, prize boundaries, callbacks and claims | `forge test --match-path 'tests/unit/*' -vv` |
| [Invariants](tests/invariant/) | Token supply, balances, fees and outstanding winnings across sequences of operations | `forge test --match-path 'tests/invariant/*' -vv` |
| [Sepolia fork](tests/fork/) | Deployment, registration, spin requests, simulated callbacks, claims and timeout refunds | `forge test --match-path 'tests/fork/*' -vv` |

### Sepolia fork tests

Create a local configuration file if you do not already have one.

```sh
cp -n .env.example .env
```

Set `SEPOLIA_RPC_URL` to enable the fork tests. The configured deployment test also requires `VRF_SUBSCRIPTION_ID` for a subscription funded with at least 0.31 Sepolia ETH. Tests skip when their required configuration is absent.

Run the full suite, including forks, with the following command.

```sh
forge test -vv
```

Fork tests run against isolated state and send no transactions to Sepolia. Live callback delivery and billing require separate verification.

### Coverage and contract sizes

```sh
forge coverage --no-match-path 'tests/fork/*' --exclude-tests --report summary
forge build --sizes
forge inspect RotaVault deployedBytecode | awk '{print (length($0)-2)/2 " runtime bytes"}'
```

Foundry v1.11.0 omits RotaVault from both summaries. The coverage total excludes the vault. The final command measures its runtime bytecode separately.

### Payout simulation

```sh
python3 scripts/simulate.py
```

The [simulation](scripts/simulate.py) uses a fixed seed and one account claiming after each spin. It illustrates how payout variance affects liquidity.

## Deployment

The [deployment script](scripts/DeployRotaVault.s.sol) supports two networks.

| Network | Chain ID | Randomness | Guide |
| --- | ---: | --- | --- |
| Anvil | 31337 | Operator-selected test results | [Deploy locally and reproduce a partial claim](docs/ANVIL.md) |
| Ethereum Sepolia | 11155111 | Chainlink VRF v2.5 | [Configure, simulate, deploy and verify](docs/SEPOLIA.md) |

## Contract usage

The vault starts active. The admin can call `stop()` and `resume()`. When `paused()` is true, purchases and new spins revert. Transfers, pending results, retries, claims, fee withdrawals and pool funding remain available.

While paused, the admin can use `withdrawAll()` to collect fees, surplus and uncommitted prize and refund funds. The vault keeps all reserved refunds and retains as much of the prize pool as needed to cover unpaid winnings plus one jackpot per open spin, up to the funded pool balance. Unspent tickets have no ETH redemption guarantee.

On Sepolia the adapter reads the coordinator callback maximum per request. The admin can change the registered gas lane and minimum native subscription balance (initially 0.31 Sepolia ETH). A failed check preserves the ticket and allowance. The admin must also fund `fillRefundPool()` separately. Each spin reserves 0.1 ETH. Three unanswered spins aged ten minutes block new spins until recovery. See [refunds and outage recovery](docs/ARCHITECTURE.md#sepolia-refunds-and-outage-recovery). See [Sepolia randomness](docs/ARCHITECTURE.md#sepolia-randomness) for gas and billing details.

1. Call `RotaVault.deposit()` with test ETH. Sending 0.35 ETH buys three ALEA and returns 0.05 ETH.
2. Approve the **wheel** to spend up to the number of tickets you intend to play. A direct token transfer to a game contract can strand credits.
3. Call `spin()` once per ticket. Save the transaction hash and the spin ID from `SpinRequested`.
4. Watch for `SpinSettled`. If no valid Sepolia callback arrives strictly before 24 hours, call `claimRefund(spinId)` for 0.1 ETH. Late results are ignored. A timely stored result remains eligible for delivery after the deadline. A successful spin transaction only confirms the request. Only `SpinSettled` reports the prize credited by the vault.
5. Call `claim()` at any time after a positive award. A partial payment leaves the balance available for another claim when liquidity returns.

## License

[MIT](LICENSE). Dependencies retain their respective licenses.
