# Local deployment with Anvil

Follow the [setup instructions](../README.md#setup) first. This example deploys `RotaVault` and `MockRandomness` on chain 31337. The operator chooses the result so the same round can be reproduced without an RPC subscription.

Start a fresh node with `anvil` in a separate terminal. In the project terminal, deploy using the first unlocked account from the default Anvil configuration.

```sh
export ETH_RPC_URL=http://127.0.0.1:8545
ADMIN=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
PLAYER=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
forge script scripts/DeployRotaVault.s.sol:DeployRotaVault \
  --rpc-url "$ETH_RPC_URL" --sender "$ADMIN" --unlocked --broadcast
```

Set `VAULT` to the vault address returned by the script. Keep the same terminal open for the remaining commands.

```sh
VAULT=0xREPLACE_WITH_VAULT_ADDRESS
TOKEN=$(cast call "$VAULT" 'token()(address)')
WHEEL=$(cast call "$VAULT" 'wheel()(address)')
MOCK=$(cast call "$WHEEL" 'provider()(address)')

cast send "$VAULT" 'deposit()' --value 0.13ether --from "$PLAYER" --unlocked
cast call "$TOKEN" 'balanceOf(address)(uint256)' "$PLAYER"
cast send "$TOKEN" 'approve(address,uint256)' "$WHEEL" 1 --from "$PLAYER" --unlocked
cast call "$WHEEL" 'previewMaxPrize()(uint256)'
```

The player receives one ALEA and a 0.03 ETH refund. The operator supplies word `999` to reproduce a jackpot on the first spin.

```sh
cast send "$WHEEL" 'spin()' --from "$PLAYER" --unlocked
cast send "$MOCK" 'fulfill(uint256,uint256)' 1 999 --from "$ADMIN" --unlocked
cast call "$VAULT" 'availablePool()(uint256)'
cast send "$VAULT" 'claim()' --from "$PLAYER" --unlocked
cast call "$VAULT" 'claimableBalance(address)(uint256)' "$PLAYER"
cast send "$VAULT" 'fill()' --value 0.91ether --from "$ADMIN" --unlocked
cast send "$VAULT" 'claim()' --from "$PLAYER" --unlocked
```

Check the balances after each step. The table shows ETH amounts. The contract returns wei.

| Step | Available pool | Player credit | ETH paid by this claim |
| --- | ---: | ---: | ---: |
| Purchase | 0.09 | 0 | — |
| Jackpot settled | 0.09 | 1.00 | — |
| First claim | 0 | 0.91 | 0.09 |
| Admin refill | 0.91 | 0.91 | — |
| Second claim | 0 | 0 | 0.91 |

For later rounds, read the request ID from the `SpinRequested` event. Display `availablePool()` as payable liquidity. The vault's raw ETH balance also includes admin fees.
