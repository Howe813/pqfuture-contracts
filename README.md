# PQ Future contracts on X Layer

This repository contains the Solidity sources for three contracts on X Layer mainnet (chain ID 196). The addresses below identify the deployment. The hashes are Keccak-256 of the full deployed runtime, including compiler metadata and immutable values, checked at block 79521917.

| Contract | Address | Runtime bytes |
| --- | --- | ---: |
| [InternalLaunchpad](src/InternalLaunchpad.sol) | [0xa374B6995F563809c117736975546a60b71e0409](https://web3.okx.com/explorer/xlayer/address/0xa374B6995F563809c117736975546a60b71e0409/contract) | 21213 |
| [PositionLocker](src/PositionLocker.sol) | [0x29abc38909a32AB6ce413cdC278306373c725812](https://web3.okx.com/explorer/xlayer/address/0x29abc38909a32AB6ce413cdC278306373c725812/contract) | 2435 |
| [PqcxToken (PQF)](src/PqcxToken.sol) | [0x7D0c832bAeB740cA1b3febe9749C4a6a40542BA2](https://web3.okx.com/explorer/xlayer/address/0x7D0c832bAeB740cA1b3febe9749C4a6a40542BA2/contract) | 2538 |

| Sourcify exact match | Runtime hash |
| --- | --- |
| [Factory](https://repo.sourcify.dev/196/0xa374B6995F563809c117736975546a60b71e0409) | `0xc1702c1b4b0c14e2a75689610d51f6705278b75a08ef3bd0d2425f96ebad64ab` |
| [Locker](https://repo.sourcify.dev/196/0x29abc38909a32AB6ce413cdC278306373c725812) | `0xce3b3643a9e714c009b421d569811c6ca08b8bfe151628f528c5263ab167257a` |
| [PQF](https://repo.sourcify.dev/196/0x7D0c832bAeB740cA1b3febe9749C4a6a40542BA2) | `0x43a3bde3d8ad1bb9980b302758c9dc6f0219482fa5a8e7f2fdaf3fbd28efc603` |

## Reproduce the build

Use Python 3.10+ and native Solidity **0.8.28+commit.7893614a**. Run from the repository root in a POSIX shell.

```sh
solc --version
python3 build.py > input.json
solc --standard-json < input.json > output.json
```

The generator checks each source against its SHA-256 digest and emits the Solidity Standard JSON input. It reads only the listed files. Compiler source unit names, including the relative OpenZeppelin prefix, are virtual keys in that input. Preserve them and the unused remappings because they affect metadata. The build uses Cancun, via IR, 200 optimizer runs and IPFS metadata. No network access or additional packages are required for compilation.

Inspect `contracts["src/<Name>.sol"]["<Name>"].evm` in the compiler output. The factory creation program before constructor arguments has Keccak-256 `0x9d2de83608128bc3db57e71364800b0181dbac298b7290f6b972d9a0a14f2c49`.

## Reconstruct the deployment

1. Use the [creation transaction](https://web3.okx.com/explorer/xlayer/tx/0x7ba4e21c8b6814d173f27963fcd454cee2a68e6c6ec4a134cf4ca6ced3abaa29) at block 79512074. Remove the exact factory creation program prefix from its input. ABI-decode the remaining public constructor data as `(address,address,address,address,uint256,bytes,bytes)`. Its Keccak-256 is `0xa83b1eedd0f6f7eb5ec7a568432f6995c93773039ee4d7c35db7ce7bcbb0fbb7`. The order is PQSBT, WOKB, treasury, platform owner, deadline, public key and proof. The deadline is 1798281696.
2. The factory created its locker with CREATE at nonce 1. The sole constructor argument is the V3 position manager `0x315e413A11AB0df498eF83873012430ca36638Ae`. The locker origin is the factory.
3. In the [PQF issuance transaction](https://web3.okx.com/explorer/xlayer/tx/0x741ce1e2c1ee6e6f5e731ce479b4d09487022f2912ebad5a656dc11a66e7e030) at block 79516707, decode the inner launch call. Append ABI-encoded name, symbol and metadata URI as three strings to the PqcxToken creation code. The argument hash is `0xe53c5cfd3b0c26cd2c1d154b8d2af6ff107ec818a8abd31d4438d71c37ee3efc`. The CREATE2 salt is `keccak256(abi.encode(creator, launchSalt))`. Use the launch event creator, not the outer transaction sender.
4. For each runtime, replace all compiler-reported `deployedBytecode.immutableReferences` byte ranges with the corresponding 32-byte left-padded addresses. In ascending declaration ID order the factory uses platform owner, locker, base asset and treasury. The locker uses manager and origin. PQF uses the factory. The platform owner and treasury were both set to `0x08fd3d5348Eedafc5535f1311c7cCC6C6f75486E`. The base asset is `0xe538905cf8410324e03A5A23C1c177a474D59b2b`. Compare the resulting bytes against on-chain code.

## Scope and licensing

The factory gates creation and curve trading on PQSBT ownership. Graduation places one V3 position NFT under the platform owner's control. Locking is optional. Residual tokens remain in the factory and count toward total supply. Code verification does not establish a security audit or guarantee liquidity.

The project sources use the [MIT license](LICENSE). The 16 imported Solidity files under [vendor/openzeppelin](vendor/openzeppelin) match OpenZeppelin Contracts 5.1.0 byte for byte and retain the [upstream MIT license](vendor/openzeppelin/LICENSE).
