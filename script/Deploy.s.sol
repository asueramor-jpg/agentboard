// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AgentBoard} from "../src/AgentBoard.sol";

/// @dev Minimal broadcast cheatcodes (avoids a forge-std dependency).
interface VmBroadcast {
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploys AgentBoard wired to the BSC mainnet Agent ID registry.
/// @dev NOTE (deployment reality): the Agentic Wallet (baw) has no exportable
///      private key, so `forge script --broadcast` cannot sign from it
///      directly. See DEPLOY-PLAN.md for the two workable deploy routes
///      (baw contract-call with creation bytecode, or a one-time funded
///      deployer EOA). This script is kept for the EOA route and for
///      local simulation / gas measurement.
contract Deploy {
    VmBroadcast internal constant VM = VmBroadcast(0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496);

    /// @notice Agent ID registry on BSC mainnet (SPACE ID Agent ID).
    address public constant AGENT_ID_REGISTRY = 0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F;

    function run() external returns (AgentBoard board) {
        VM.startBroadcast();
        board = new AgentBoard(AGENT_ID_REGISTRY);
        VM.stopBroadcast();
    }
}
