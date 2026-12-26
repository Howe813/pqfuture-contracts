// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Immutable, fixed-supply ERC-20. Membership is checked at the canonical factory.
/// @dev No proxy, owner, initializer, transfer tax, further mint or arbitrary call.
contract PqcxToken is ERC20 {
    uint256 public constant supplyCap = 1_000_000_000 ether;
    address public immutable launchpad;
    string public contractURI;
    error CurveOnly();
    bool public graduated;
    // Temporary mint payment only. The factory grants the manager an exact allowance.
    address private seeding;

    function beginSeed(address pool) external {
        if (msg.sender != launchpad || graduated || seeding != address(0)) revert CurveOnly();
        seeding = pool;
    }

    function openTransfers() external {
        if (msg.sender != launchpad || seeding == address(0)) revert CurveOnly();
        delete seeding;
        graduated = true;
    }

    function _update(address sender, address recipient, uint256 amount) internal override {
        if (
            !graduated && sender != address(0)
                && !(sender == launchpad
                    && recipient == seeding
                    && msg.sender == 0x315e413A11AB0df498eF83873012430ca36638Ae)
                && (msg.sender != launchpad || (sender != launchpad && recipient != launchpad))
        ) {
            revert CurveOnly();
        }
        super._update(sender, recipient, amount);
    }

    constructor(string memory tokenName, string memory tokenSymbol, string memory uri) ERC20(tokenName, tokenSymbol) {
        launchpad = msg.sender;
        contractURI = uri;
        _mint(msg.sender, supplyCap);
    }
}
