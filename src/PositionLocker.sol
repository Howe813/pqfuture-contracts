// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }
    function mint(MintParams calldata p) external payable returns (uint256, uint128, uint256, uint256);
    function factory() external view returns (address);
    function WETH9() external view returns (address);
    function ownerOf(uint256 tokenId) external view returns (address);
    function approve(address to, uint256 tokenId) external;
    function transferFrom(address from, address to, uint256 tokenId) external;
    function positions(uint256 tokenId)
        external
        view
        returns (
            uint96 nonce,
            address operator,
            address token0,
            address token1,
            uint24 fee,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            uint256 feeGrowthInside0LastX128,
            uint256 feeGrowthInside1LastX128,
            uint128 tokensOwed0,
            uint128 tokensOwed1
        );
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event IncreaseLiquidity(uint256 indexed tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    event DecreaseLiquidity(uint256 indexed tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    event Collect(uint256 indexed tokenId, address recipient, uint256 amount0, uint256 amount1);
}

interface IOrigin {
    function positionToken(uint256) external view returns (address);
}

contract PositionLocker {
    IManager public immutable manager;
    IOrigin public immutable origin;

    struct Lock {
        address beneficiary;
        uint128 liquidity;
        uint256 unlockTime;
        bool released;
    }
    mapping(uint256 => Lock) public locks;
    event Locked(
        uint256 indexed tokenId,
        address indexed token,
        address indexed beneficiary,
        uint128 liquidity,
        uint256 unlockTime
    );
    event Released(uint256 indexed tokenId, address indexed token, address indexed beneficiary, uint128 liquidity);
    error InvalidLock();

    constructor(IManager m) {
        origin = IOrigin(msg.sender);
        manager = m;
    }

    function currentLiquidity(uint256 id) public view returns (uint128 liquidity) {
        (,,,,,,, liquidity,,,,) = manager.positions(id);
    }

    function lock(uint256 id, uint256 until) external {
        address token = origin.positionToken(id);
        Lock memory prior = locks[id];
        if (
            token == address(0) || until <= block.timestamp || manager.ownerOf(id) != msg.sender
                || (prior.beneficiary != address(0) && !prior.released)
        ) revert InvalidLock();
        uint128 amount = currentLiquidity(id);
        if (amount == 0) revert InvalidLock();
        locks[id] = Lock(msg.sender, amount, until, false);
        manager.transferFrom(msg.sender, address(this), id);
        if (manager.ownerOf(id) != address(this)) revert InvalidLock();
        emit Locked(id, token, msg.sender, amount, until);
    }

    function release(uint256 id) external {
        Lock storage l = locks[id];
        if (l.beneficiary != msg.sender || l.released || block.timestamp < l.unlockTime) revert InvalidLock();
        l.released = true;
        uint128 amount = currentLiquidity(id);
        manager.transferFrom(address(this), l.beneficiary, id);
        emit Released(id, origin.positionToken(id), l.beneficiary, amount);
    }
}
