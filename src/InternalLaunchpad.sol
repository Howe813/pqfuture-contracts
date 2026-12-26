// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {CurveMath} from "./CurveMath.sol";
import {PqcxToken} from "./PqcxToken.sol";
import {ActionProof, IWrappedOKB} from "./Interfaces.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IManager, PositionLocker} from "./PositionLocker.sol";

interface IDex {
    function getPool(address, address, uint24) external view returns (address);
    function createPool(address, address, uint24) external returns (address);
}

interface IV3 {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function initialize(uint160) external;
    function swap(address, bool, int256, uint160, bytes calldata) external returns (int256, int256);
}

contract InternalLaunchpad is ReentrancyGuard {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    uint256 public constant LAUNCHED_TOKEN_SUPPLY = CurveMath.SUPPLY;
    uint256 public constant CURVE_PLATFORM_FEE_BPS = 100;
    mapping(address token => CurveMath.State) public curves;
    uint256 public constant GRADUATION_RESERVE = CurveMath.TARGET;
    uint256 public constant POOL_SEED = CurveMath.SEED;
    mapping(address => bool) public graduated;
    mapping(address => uint256) public lockedRemainder;
    error WrongPhase();
    address public immutable platformOwner;
    PositionLocker public immutable locker;
    address public constant V3_FACTORY = 0x4B2ab38DBF28D31D467aA8993f6c2585981D6804;
    IManager public constant POSITION_MANAGER = IManager(0x315e413A11AB0df498eF83873012430ca36638Ae);
    mapping(address => address) public poolOf;
    mapping(address => uint256) public positionId;
    mapping(uint256 => address) public positionToken;
    mapping(address => uint256) public baseDust;
    event PlatformConfigured(address indexed platformOwner, address indexed locker, address indexed manager);
    event Graduated(
        address indexed token,
        address indexed pool,
        uint256 indexed tokenId,
        address owner,
        uint160 sqrtPriceX96,
        uint128 liquidity,
        uint256 tokenSeeded,
        uint256 baseSeeded,
        uint256 remainder,
        uint256 baseDust
    );
    event Refunded(address indexed token, address indexed trader, uint256 amount);
    event CurveSwap(
        address indexed token,
        address indexed trader,
        bool isBuy,
        uint256 grossBase,
        uint256 tokenAmount,
        uint256 platformFee,
        uint256 reserve,
        uint256 sold
    );
    uint256 public constant OPENING_VIRTUAL_MARKET_CAP = CurveMath.VIRTUAL;
    uint256 public constant TRADE_FEE_BPS = 100;
    address public constant ML_DSA_65 = address(bytes20(hex"786c617965720000000000000000000000000100"));
    bytes32 public constant LAUNCH_DOMAIN = keccak256("PQF:EXTERNAL-V3:50-125:1:XLAYER:ML-DSA-65:LAUNCH:2");
    bytes32 public constant DEPLOY_DOMAIN = keccak256("PQF:EXTERNAL-V3:50-125:1:XLAYER:ML-DSA-65:DEPLOY:1");
    bytes32 public constant ACTION_DOMAIN = keccak256("PQF:EXTERNAL-V3:50-125:1:XLAYER:ML-DSA-65:ACTION:2");
    uint8 private constant BUY = 1;
    uint8 private constant SELL = 2;
    event ActionVerified(
        address indexed actor, address indexed token, uint8 indexed action, bytes32 publicKeyHash, bytes32 digest
    );

    struct Proof {
        bytes32 publicKeyHash;
        bytes32 digest;
    }
    Proof public deploymentProof;
    event DeploymentVerified(
        address indexed deployer, address indexed treasury, bytes32 indexed publicKeyHash, bytes32 digest
    );
    mapping(address token => Proof) public proofOf;
    mapping(address creator => mapping(bytes32 salt => bool)) public usedSalt;
    error InvalidSignature();
    error SaltAlreadyUsed();
    event LaunchVerified(address indexed creator, address indexed token, bytes32 indexed publicKeyHash, bytes32 digest);

    address public constant PQSBT = 0xb6cFCEf7BFA347e9976d2a22Eec6b8E48002Db04;
    error HolderRequired(address account);
    mapping(address => address) public creatorOf;
    event InternalLaunch(
        address indexed creator,
        address indexed token,
        uint256 creatorTokenOut,
        string name,
        string symbol,
        string metadataURI
    );

    function eligible(address account) public view returns (bool) {
        (bool ok, bytes memory data) = PQSBT.staticcall(abi.encodeCall(IERC20.balanceOf, (account)));
        return ok && data.length == 32 && abi.decode(data, (uint256)) > 0;
    }

    function _requireHolder() private view {
        if (!eligible(msg.sender)) revert HolderRequired(msg.sender);
    }
    address public immutable baseAsset;
    address public immutable treasury;

    struct LaunchParams {
        string name;
        string symbol;
        string metadataURI;
        bytes32 salt;
        uint256 minTokenOut;
        uint256 deadline;
    }
    mapping(address account => mapping(address currency => uint256 amount)) public claimable;
    address[] public allTokens;
    error InvalidConfiguration();
    error InvalidInput();
    error Expired();
    error UnknownToken();
    error UnexpectedPayment();
    error Slippage();
    error NativeTransferFailed();
    event Trade(address indexed trader, address indexed token, bool isBuy, uint256 amountIn, uint256 amountOut);
    event TradeFeeCharged(address indexed trader, address indexed token, bool isBuy, uint256 wokbAmount);
    event FeesClaimed(address indexed account, address indexed currency, address indexed recipient, uint256 amount);

    constructor(
        address sbt_,
        address wokb_,
        address treasury_,
        address owner_,
        uint256 deadline,
        bytes memory publicKey,
        bytes memory signature
    ) {
        if (
            owner_ == address(0) || owner_ == address(this) || owner_ == address(POSITION_MANAGER)
                || block.chainid != 196 || sbt_ != PQSBT || sbt_.code.length == 0
                || wokb_ != 0xe538905cf8410324e03A5A23C1c177a474D59b2b || treasury_ == address(this)
                || wokb_.code.length == 0 || treasury_ == address(0) || IWrappedOKB(wokb_).decimals() != 18
        ) revert InvalidConfiguration();
        if (
            POSITION_MANAGER.factory() != V3_FACTORY || POSITION_MANAGER.WETH9() != wokb_ || V3_FACTORY.code.length == 0
        ) {
            revert InvalidConfiguration();
        }
        _deadline(deadline);
        if (deadline > block.timestamp + 15 minutes) revert InvalidInput();
        if (publicKey.length != 1952 || signature.length != 3309) revert InvalidSignature();
        // Hash the creation program itself, excluding its ABI-encoded constructor
        // arguments. During creation, CODECOPY reads this exact initcode.
        uint256 argumentSize = abi.encode(sbt_, wokb_, treasury_, owner_, deadline, publicKey, signature).length;
        uint256 size;
        assembly ("memory-safe") { size := codesize() }
        bytes memory program = new bytes(size - argumentSize);
        assembly ("memory-safe") { codecopy(add(program, 32), 0, mload(program)) }
        bytes32 keyHash = keccak256(publicKey);
        bytes32 digest = keccak256(
            abi.encode(
                DEPLOY_DOMAIN,
                block.chainid,
                address(this),
                msg.sender,
                sbt_,
                wokb_,
                treasury_,
                owner_,
                keccak256(program),
                deadline,
                keyHash
            )
        );
        _verifySignature(publicKey, signature, digest);
        baseAsset = wokb_;
        treasury = treasury_;
        platformOwner = owner_;
        locker = new PositionLocker(POSITION_MANAGER);
        if (owner_ == address(locker)) revert InvalidConfiguration();
        deploymentProof = Proof(keyHash, digest);
        emit DeploymentVerified(msg.sender, treasury_, keyHash, digest);
        emit PlatformConfigured(owner_, address(locker), address(POSITION_MANAGER));
    }

    receive() external payable {
        if (msg.sender != baseAsset) revert UnexpectedPayment();
    }

    function tokenCount() external view returns (uint256) {
        return allTokens.length;
    }

    function predictToken(
        address creator,
        bytes32 salt,
        string calldata name,
        string calldata symbol,
        string calldata metadataURI
    ) public view returns (address) {
        bytes32 initHash = keccak256(
            abi.encodePacked(type(PqcxToken).creationCode, abi.encode(name, symbol, metadataURI))
        );
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(this), keccak256(abi.encode(creator, salt)), initHash)
                    )
                )
            )
        );
    }

    /// @dev Salt is a 256-bit per-creator nonce. All economic terms and IPFS metadata are bound
    /// to the signature. Wallet authentication is still supplied by the outer transaction.
    function launchDigest(address creator, LaunchParams calldata p, uint256 value, bytes32 publicKeyHash)
        public
        view
        returns (bytes32)
    {
        bytes32 terms = keccak256(
            abi.encode(
                LAUNCHED_TOKEN_SUPPLY,
                OPENING_VIRTUAL_MARKET_CAP,
                TRADE_FEE_BPS,
                CURVE_PLATFORM_FEE_BPS,
                baseAsset,
                PQSBT,
                treasury
            )
        );
        return keccak256(
            abi.encode(
                LAUNCH_DOMAIN,
                block.chainid,
                address(this),
                creator,
                keccak256(bytes(p.name)),
                keccak256(bytes(p.symbol)),
                keccak256(bytes(p.metadataURI)),
                p.salt,
                value,
                p.minTokenOut,
                p.deadline,
                publicKeyHash,
                terms
            )
        );
    }

    function _verify(LaunchParams calldata p, bytes calldata publicKey, bytes calldata signature)
        private
        view
        returns (Proof memory proof)
    {
        if (publicKey.length != 1952 || signature.length != 3309) revert InvalidSignature();
        proof.publicKeyHash = keccak256(publicKey);
        proof.digest = launchDigest(msg.sender, p, msg.value, proof.publicKeyHash);
        _verifySignature(publicKey, signature, proof.digest);
    }

    function _verifySignature(bytes memory publicKey, bytes memory signature, bytes32 digest) private view {
        // X Layer FIPS 204 precompile, raw pk || signature || 32-byte digest, no ABI prefix.
        // An empty response (including on a chain without this precompile) must never succeed.
        (bool ok, bytes memory result) = ML_DSA_65.staticcall(abi.encodePacked(publicKey, signature, digest));
        if (!ok || result.length != 32 || abi.decode(result, (uint256)) != 1) revert InvalidSignature();
    }

    function quoteCurve(address token, bool isBuy, uint256 amount) external view returns (CurveMath.Fill memory) {
        if (creatorOf[token] == address(0)) revert UnknownToken();
        return CurveMath.fill(curves[token], graduated[token], isBuy, amount);
    }

    function launch(LaunchParams calldata p, bytes calldata publicKey, bytes calldata signature)
        external
        payable
        nonReentrant
        returns (address token, uint256 tokenOut, uint256 tradeFee, uint256 okbSpent)
    {
        _requireHolder();
        _deadline(p.deadline);
        if (
            bytes(p.name).length == 0 || bytes(p.name).length > 64 || bytes(p.symbol).length == 0
                || bytes(p.symbol).length > 16 || bytes(p.metadataURI).length == 0 || bytes(p.metadataURI).length > 8192
                || p.salt == bytes32(0) || (msg.value == 0) != (p.minTokenOut == 0)
                || p.deadline > block.timestamp + 15 minutes
        ) revert InvalidInput();
        if (usedSalt[msg.sender][p.salt]) revert SaltAlreadyUsed();
        Proof memory proof = _verify(p, publicKey, signature);
        usedSalt[msg.sender][p.salt] = true;
        token = address(new PqcxToken{salt: keccak256(abi.encode(msg.sender, p.salt))}(p.name, p.symbol, p.metadataURI));
        if (
            IERC20(token).totalSupply() != LAUNCHED_TOKEN_SUPPLY
                || IERC20(token).balanceOf(address(this)) != LAUNCHED_TOKEN_SUPPLY
        ) {
            revert InvalidInput();
        }
        proofOf[token] = proof;
        emit LaunchVerified(msg.sender, token, proof.publicKeyHash, proof.digest);
        creatorOf[token] = msg.sender;
        allTokens.push(token);
        if (msg.value > 0) (tokenOut, tradeFee, okbSpent) = _curveBuy(token, msg.value, p.minTokenOut, msg.sender);

        emit InternalLaunch(msg.sender, token, tokenOut, p.name, p.symbol, p.metadataURI);
    }

    function _curveFill(address token, address trader, bool isBuy, CurveMath.Fill memory q) private {
        curves[token] = CurveMath.State(q.reserve.toUint128(), q.sold.toUint128());
        _creditTradeFee(creatorOf[token], q.routeFee);
        claimable[treasury][baseAsset] += q.platformFee;
        emit CurveSwap(token, trader, isBuy, q.gross, q.tokenAmount, q.platformFee, q.reserve, q.sold);
        uint256 net = q.gross - q.routeFee - q.platformFee;
        emit Trade(trader, token, isBuy, isBuy ? q.gross : q.tokenAmount, isBuy ? q.tokenAmount : net);
        emit TradeFeeCharged(trader, token, isBuy, q.routeFee);
    }

    function _curveBuy(address token, uint256 amount, uint256 minOut, address recipient)
        private
        returns (uint256, uint256, uint256)
    {
        if (creatorOf[token] == address(0)) revert UnknownToken();
        _requireHolder();
        CurveMath.Fill memory q = CurveMath.fill(curves[token], graduated[token], true, amount);
        if (q.tokenAmount < minOut) revert Slippage();
        IWrappedOKB(baseAsset).deposit{value: q.gross}();
        _curveFill(token, recipient, true, q);
        IERC20(token).safeTransfer(recipient, q.tokenAmount);
        if (q.graduated) _graduate(token);
        if (q.refund != 0) {
            (bool ok,) = recipient.call{value: q.refund}("");
            if (!ok) revert NativeTransferFailed();
            emit Refunded(token, recipient, q.refund);
        }
        return (q.tokenAmount, q.routeFee, q.gross);
    }

    function _curveSell(address token, uint256 amount, uint256 minOut) private returns (uint256, uint256, uint256) {
        CurveMath.Fill memory q = CurveMath.fill(curves[token], graduated[token], false, amount);
        uint256 out = q.gross - q.routeFee - q.platformFee;
        if (out < minOut) revert Slippage();
        _curveFill(token, msg.sender, false, q);
        _sendOKB(msg.sender, out);
        return (out, q.routeFee, amount);
    }

    function _authorize(
        uint8 action,
        address actor,
        address token,
        address recipient,
        uint256 amount,
        uint256 minOut,
        uint256 deadline,
        ActionProof calldata auth
    ) private {
        _deadline(deadline);
        if (deadline > block.timestamp + 15 minutes || amount == 0 || minOut == 0 || auth.salt == bytes32(0)) {
            revert InvalidInput();
        }
        if (auth.graduated || graduated[token]) revert WrongPhase();
        if (auth.publicKey.length != 1952 || auth.signature.length != 3309) revert InvalidSignature();
        if (usedSalt[actor][auth.salt]) revert SaltAlreadyUsed();
        bytes32 keyHash = keccak256(auth.publicKey);
        bytes32 digest = keccak256(
            abi.encode(
                ACTION_DOMAIN,
                block.chainid,
                address(this),
                actor,
                action,
                token,
                recipient,
                amount,
                minOut,
                deadline,
                auth.salt,
                keyHash,
                auth.graduated
            )
        );
        _verifySignature(auth.publicKey, auth.signature, digest);
        usedSalt[actor][auth.salt] = true;
        emit ActionVerified(actor, token, action, keyHash, digest);
    }

    function buy(address token, uint256 minOut, uint256 deadline, ActionProof calldata auth)
        external
        payable
        nonReentrant
        returns (uint256 out, uint256 tradeFee, uint256 okbSpent)
    {
        _authorize(BUY, msg.sender, token, msg.sender, msg.value, minOut, deadline, auth);
        return _curveBuy(token, msg.value, minOut, msg.sender);
    }

    function sell(address token, uint256 amount, uint256 minOut, uint256 deadline, ActionProof calldata auth)
        external
        nonReentrant
        returns (uint256 out, uint256 tradeFee, uint256 tokenSpent)
    {
        _authorize(SELL, msg.sender, token, msg.sender, amount, minOut, deadline, auth);

        if (creatorOf[token] == address(0)) revert UnknownToken();
        _requireHolder();
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        return _curveSell(token, amount, minOut);
    }

    function _creditTradeFee(address creator, uint256 amount) private {
        uint256 half = amount / 2;
        claimable[creator][baseAsset] += half;
        claimable[treasury][baseAsset] += amount - half;
    }

    function claimFees(address currency, address recipient) external nonReentrant returns (uint256 amount) {
        if (recipient == address(0) || recipient == address(this) || currency != baseAsset) revert InvalidInput();
        amount = claimable[msg.sender][currency];
        claimable[msg.sender][currency] = 0;
        if (amount > 0) IERC20(currency).safeTransfer(recipient, amount);
        emit FeesClaimed(msg.sender, currency, recipient, amount);
    }

    function _deadline(uint256 deadline) private view {
        if (block.timestamp > deadline) revert Expired();
    }

    function _sendOKB(address recipient, uint256 amount) private {
        IWrappedOKB(baseAsset).withdraw(amount);
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert NativeTransferFailed();
    }

    // An empty pre-initialized pool may move to the opening price for free.
    // Never pay to move somebody else's position.
    function uniswapV3SwapCallback(int256 d0, int256 d1, bytes calldata) external pure {
        if (d0 != 0 || d1 != 0) revert UnexpectedPayment();
    }

    function _graduate(address token) private {
        bool first = token < baseAsset;
        (address a, address b) = first ? (token, baseAsset) : (baseAsset, token);
        uint160 price = Math.sqrt(
                Math.mulDiv(
                    first ? CurveMath.END_FDV : LAUNCHED_TOKEN_SUPPLY,
                    1 << 192,
                    first ? LAUNCHED_TOKEN_SUPPLY : CurveMath.END_FDV
                )
            )
            .toUint160();
        IDex dex = IDex(V3_FACTORY);
        address pool = dex.getPool(a, b, 10000);
        if (pool == address(0)) pool = dex.createPool(a, b, 10000);
        IV3 v = IV3(pool);
        if (pool != dex.getPool(a, b, 10000) || v.token0() != a || v.token1() != b || v.fee() != 10000) {
            revert InvalidConfiguration();
        }
        (uint160 current,,,,,,) = v.slot0();
        if (current == 0) v.initialize(price);
        else if (current != price) v.swap(address(this), current > price, 1, price, "");
        (current,,,,,,) = v.slot0();
        if (current != price) revert InvalidConfiguration();
        address manager = address(POSITION_MANAGER);
        uint256 balance = IERC20(baseAsset).balanceOf(address(this));
        if (IERC20(token).balanceOf(address(this)) != POOL_SEED + CurveMath.REMAINDER) revert InvalidConfiguration();
        PqcxToken(token).beginSeed(pool);
        IERC20(token).forceApprove(manager, POOL_SEED);
        IERC20(baseAsset).forceApprove(manager, GRADUATION_RESERVE);
        (uint256 id, uint128 liq, uint256 n0, uint256 n1) = POSITION_MANAGER.mint(
            IManager.MintParams(
                a,
                b,
                10000,
                -887200,
                887200,
                first ? POOL_SEED : GRADUATION_RESERVE,
                first ? GRADUATION_RESERVE : POOL_SEED,
                1,
                1,
                platformOwner,
                block.timestamp
            )
        );
        IERC20(token).forceApprove(manager, 0);
        IERC20(baseAsset).forceApprove(manager, 0);
        (uint256 nt, uint256 nb) = first ? (n0, n1) : (n1, n0);
        uint256 dust = GRADUATION_RESERVE - nb;
        uint256 rem = CurveMath.REMAINDER + POOL_SEED - nt;
        (,, address t0, address t1, uint24 fee, int24 lo, int24 hi, uint128 actual,,,,) = POSITION_MANAGER.positions(id);
        if (
            id == 0 || liq == 0 || actual != liq || t0 != a || t1 != b || fee != 10000 || lo != -887200 || hi != 887200
                || POSITION_MANAGER.ownerOf(id) != platformOwner || positionToken[id] != address(0) || dust > 1e6
                || POOL_SEED - nt > 1e12 || IERC20(token).balanceOf(address(this)) != rem
                || IERC20(baseAsset).balanceOf(address(this)) != balance - nb
        ) revert InvalidConfiguration();
        poolOf[token] = pool;
        positionId[token] = id;
        positionToken[id] = token;
        lockedRemainder[token] = rem;
        baseDust[token] = dust;
        graduated[token] = true;
        PqcxToken(token).openTransfers();
        emit Graduated(token, pool, id, platformOwner, price, liq, nt, nb, rem, dust);
    }
}
