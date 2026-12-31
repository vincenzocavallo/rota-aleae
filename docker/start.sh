#!/bin/sh
set -eu

export ETH_RPC_URL=http://127.0.0.1:8545
admin=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
mkdir -p local-contracts
# Invalidate the previous readiness marker on container restart.
: > local-contracts/addresses.json
forge build
for contract in RotaVault AleaToken RotaWheel MockRandomness; do
    forge inspect "$contract" abi --json > "local-contracts/$contract.json"
done

anvil --host 0.0.0.0 --chain-id 31337 --silent &
node=$!
trap 'kill "$node" 2>/dev/null || true' EXIT
trap 'exit 0' TERM INT
attempt=0
until chain=$(cast chain-id 2>/dev/null); do
    kill -0 "$node"
    attempt=$((attempt + 1))
    [ "$attempt" -lt 30 ] || exit 1
    sleep 1
done
[ "$chain" = 31337 ] && [ "$(cast nonce "$admin")" = 0 ] || {
    echo "Expected a fresh Anvil chain (31337)" >&2
    exit 1
}

# The deployment script creates the vault in the first transaction.
vault=$(cast compute-address "$admin" --nonce 0)
forge script scripts/DeployRotaVault.s.sol:DeployRotaVault \
    --rpc-url "$ETH_RPC_URL" --sender "$admin" --unlocked --broadcast
token=$(cast call "$vault" 'token()(address)')
wheel=$(cast call "$vault" 'wheel()(address)')
mock=$(cast call "$wheel" 'provider()(address)')
[ "$(cast call "$mock" 'operator()(address)')" = "$admin" ]
[ "$(cast call "$token" 'symbol()(string)')" = '"ALEA"' ]

cat > local-contracts/addresses.json <<JSON
{
  "chainId": 31337,
  "RotaVault": "$vault",
  "AleaToken": "$token",
  "RotaWheel": "$wheel",
  "MockRandomness": "$mock"
}
JSON
cat local-contracts/addresses.json
echo "Rota Aleae ready at http://127.0.0.1:8545"
wait "$node"
