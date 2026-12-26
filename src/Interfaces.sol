// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IWrappedOKB {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
    function decimals() external view returns (uint8);
}

struct ActionProof {
    bytes32 salt;
    bytes publicKey;
    bytes signature;
    bool graduated;
}
