#!/bin/bash
# Fund deployer/operator on local Anvil (8645), then deploy Jalur A stack.
# Run with: bash scripts/fund-and-deploy-anvil.sh
set -euo pipefail

cd "$(dirname "$0")/.."
source .env

ANVIL_RPC="http://localhost:8645"
ANVIL_DEFAULT_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

DEPLOYER_ADDRESS="$(cast wallet address "$DEPLOYER_PRIVATE_KEY")"

echo "Funding deployer: $DEPLOYER_ADDRESS"
cast send "$DEPLOYER_ADDRESS" --value 10ether --rpc-url "$ANVIL_RPC" --private-key "$ANVIL_DEFAULT_KEY"

echo "Funding operator: $OPERATOR_ADDRESS"
cast send "$OPERATOR_ADDRESS" --value 10ether --rpc-url "$ANVIL_RPC" --private-key "$ANVIL_DEFAULT_KEY"

echo "Deploying PlasmaToken..."
forge create src/PlasmaToken.sol:PlasmaToken \
  --rpc-url "$ANVIL_RPC" \
  --private-key "$DEPLOYER_PRIVATE_KEY" \
  --broadcast \
  --constructor-args "Plasma Token" "PLASMA" 1000000000000000000000000

echo "Deploying RootChainUTXO..."
forge script script/DeployUTXO.s.sol:DeployUTXO --rpc-url "$ANVIL_RPC" --broadcast

echo "Deploying PlasmaChainUTXO (L2)..."
forge script script/DeployUTXO.s.sol:DeployL2UTXO --rpc-url "$ANVIL_RPC" --broadcast

echo "Deploying PlasmaChainUTXOMerkle (L2 benchmark baseline)..."
forge script script/DeployUTXOMerkle.s.sol:DeployL2UTXOMerkle --rpc-url "$ANVIL_RPC" --broadcast

echo ""
echo "Done. Copy the addresses printed above into .env:"
echo "  PLASMA_TOKEN_ADDRESS, ROOT_CHAIN_UTXO_ADDRESS,"
echo "  PLASMA_CHAIN_UTXO_ADDRESS, PLASMA_CHAIN_UTXO_MERKLE_ADDRESS"
