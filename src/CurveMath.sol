// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @dev All quantities are 18-decimal base units. The virtual 50 OKB is
/// never deposited, payable or included in fees. No floating-point math.
library CurveMath {
    uint256 internal constant SUPPLY = 1_000_000_000 ether;
    uint256 internal constant VIRTUAL = 50 ether;
    uint256 internal constant TARGET = 125 ether;
    uint256 internal constant FINAL_SOLD = SUPPLY * TARGET / (VIRTUAL + TARGET);
    uint256 internal constant END_FDV = (VIRTUAL + TARGET) * (VIRTUAL + TARGET) / VIRTUAL;
    uint256 internal constant SEED = SUPPLY * TARGET / END_FDV;
    uint256 internal constant REMAINDER = SUPPLY - FINAL_SOLD - SEED;

    struct State {
        uint128 reserve;
        uint128 sold;
    }

    struct Fill {
        uint256 tokenAmount;
        uint256 gross;
        uint256 routeFee;
        uint256 platformFee;
        uint256 reserve;
        uint256 sold;
        uint256 refund;
        bool graduated;
    }
    error BadCurveTrade();

    function fill(State memory m, bool pool, bool buy, uint256 amount) internal pure returns (Fill memory q) {
        if (pool) revert BadCurveTrade();
        if (amount == 0 || (!buy && amount > m.sold)) revert BadCurveTrade();
        uint256 x = m.reserve;

        if (buy) {
            // net(g) = g-floor(g/50); choose the first gross on a plateau.
            uint256 room = TARGET - x;
            q.gross = Math.min(amount, room + (room - 1) / 49);
            q.refund = amount - q.gross;
            q.reserve = x + q.gross - q.gross / 50;
            if (q.reserve > type(uint128).max) revert BadCurveTrade();
            q.sold = SUPPLY * q.reserve / (VIRTUAL + q.reserve);
            q.tokenAmount = q.sold - m.sold;
        } else {
            q.sold = m.sold - amount;
            q.tokenAmount = amount;
            q.reserve = Math.ceilDiv(VIRTUAL * q.sold, SUPPLY - q.sold);
            q.gross = x - q.reserve;
        }
        if (q.gross == 0 || q.tokenAmount == 0) revert BadCurveTrade();
        q.graduated = q.reserve == TARGET;
        q.routeFee = q.gross / 100;
        q.platformFee = q.gross / 50 - q.routeFee;
    }
}
