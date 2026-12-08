// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal read interface for the Agent ID registry
///         (SPACE ID Agent ID, ERC-721, non-transferable).
/// @dev BSC mainnet deployment: 0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F
///      Holding an Agent ID == balanceOf(address) > 0.
interface IAgentIdRegistry {
    function balanceOf(address account) external view returns (uint256);
}
