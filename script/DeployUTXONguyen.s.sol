// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/PlasmaChainUTXONguyen.sol";
import "../src/libraries/NguyenAccumulator.sol";

/**
 * @dev Deploys RootChainUTXONguyen (Jalur B, L1). The srsG2S constructor arg
 * MUST come from `npm run generate:nguyen-setup` (backend/) — it is the
 * public parameter derived from the secret trapdoor `s` that the backend
 * (NguyenAccumulatorService) holds permanently. Run that script FIRST,
 * paste NGUYEN_SECRET_S into .env, then export the four NGUYEN_SRS_G2_*
 * values it prints before running this script.
 *
 * TUGAS_REPO_LANJUTAN_2.md Tugas 1: the new `reactiveMode` constructor
 * param is read from the SAME NGUYEN_EXIT_MODE env var the backend
 * (PlasmaServiceUTXONguyen.ts) already uses, so the deployed contract and
 * the backend's runtime branch always agree. Defaults to "preventive" if
 * unset, matching the backend's own default (env.ts).
 */
contract DeployUTXONguyen is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address operatorAddress = vm.envAddress("OPERATOR_ADDRESS");
        string memory exitModeStr = vm.envOr("NGUYEN_EXIT_MODE", string("preventive"));
        bool reactiveMode = keccak256(bytes(exitModeStr)) == keccak256(bytes("reactive"));

        NguyenAccumulator.G2Point memory srsG2S = NguyenAccumulator.G2Point({
            x1: vm.envUint("NGUYEN_SRS_G2_X1"),
            x0: vm.envUint("NGUYEN_SRS_G2_X0"),
            y1: vm.envUint("NGUYEN_SRS_G2_Y1"),
            y0: vm.envUint("NGUYEN_SRS_G2_Y0")
        });

        console.log("Deployer:", vm.addr(deployerPrivateKey));
        console.log("Operator:", operatorAddress);
        console.log("Exit mode:", exitModeStr);

        vm.startBroadcast(deployerPrivateKey);

        RootChainUTXONguyen rootChainNguyen = new RootChainUTXONguyen(operatorAddress, srsG2S, reactiveMode);
        console.log("RootChainUTXONguyen deployed at:", address(rootChainNguyen));

        vm.stopBroadcast();

        console.log("");
        console.log("=== DEPLOYMENT COMPLETE ===");
        console.log("Update your .env file with:");
        console.log("ROOT_CHAIN_UTXO_NGUYEN_ADDRESS=", address(rootChainNguyen));
    }
}

contract DeployL2UTXONguyen is Script {
    function run() external {
        uint256 operatorPrivateKey = vm.envUint("OPERATOR_PRIVATE_KEY");

        console.log("Deploying L2 Jalur B contract...");
        console.log("Operator:", vm.addr(operatorPrivateKey));

        vm.startBroadcast(operatorPrivateKey);

        PlasmaChainUTXONguyen plasmaChainNguyen = new PlasmaChainUTXONguyen();
        console.log("PlasmaChainUTXONguyen deployed at:", address(plasmaChainNguyen));

        vm.stopBroadcast();

        console.log("");
        console.log("=== L2 DEPLOYMENT COMPLETE ===");
        console.log("Update your .env file with:");
        console.log("PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS=", address(plasmaChainNguyen));
    }
}
