This repository holds the smart contracts of the Taiko DAO: an Aragon OSx DAO with an optimistic token voting plugin, a standard multisig and an emergency multisig, a signer list and an encryption registry. The contracts are live on Ethereum mainnet and control the DAO.

Look hardest at:

- Who can create, approve, veto and execute proposals, and any way to do so without the required permission, approvals or waiting time.
- Permissions granted or left behind by the plugin setups, the factory and the scripts.
- Changes to upgradeable contracts: the storage layout must stay compatible with the deployed version, and a new initializer must not be callable by others or twice.
- What happens to proposals that are open during an upgrade or a change of the settings or the signers.

The CI already builds the contracts, runs all tests, formats the code, and checks that the `*_Layout.sol` files are up to date and compatible. Don't repeat what these checks report, but do report a change that weakens, skips or bypasses one of them.

`*_Layout.sol` files are generated. Contracts in `lib/` are dependencies.
