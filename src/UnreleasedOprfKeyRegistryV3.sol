// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {IOprfKeyRegistryV3} from "./IOprfKeyRegistryV3.sol";
import {OprfKeyGen} from "./OprfKeyGen.sol";

/// @title OPRF Key Registry V3
/// @notice Third version of `OprfKeyRegistry`: the key generation and reshare run off-chain and the registry only
/// starts a session, registers its result once every participant signed it, and lets the admin abort it.
/// @dev Change list for this version:
/// - Does not inherit `OprfKeyRegistryV2`. The storage layout of V2 is re-declared slot by slot, so that an upgrade
///   keeps all registered keys, peers and admins. State that V3 no longer uses stays as `__deprecated_*` placeholder
///   because removing it would shift the slots after it. V3 never writes the placeholders.
/// - The only read of a placeholder is the deleted marker of `__deprecated_runningKeyGens`, so that a key id deleted
///   under V2 can never be used again.
/// - `oprfKeys` extends the registered key of V2 within the slot of its epoch by the deleted marker and the id of
///   the active session of the key.
/// - Adds the session counter, the sessions, the index of the active sessions and the append-only list of deleted
///   key ids.
/// - Adds a pause switch for the owner (`PausableUpgradeable`, namespaced storage): while paused, `initKeyGen` and
///   `initReshare` revert. Running sessions can still be finalized or aborted.
/// - Adds `initialize` for new deployments. It is `reinitializer(2)`, since V1 used version 1.
/// @custom:oz-upgrades-from OprfKeyRegistryV2
contract UnreleasedOprfKeyRegistryV3 is Initializable, Ownable2StepUpgradeable, PausableUpgradeable, UUPSUpgradeable {
    /// @notice The most parties the registry supports, the width of the producer bitmask of a session.
    uint16 public constant MAX_PEERS = 16;

    /// @dev The session id of the first session of a new deployment. 0 is reserved for "no active session".
    uint32 internal constant FIRST_SESSION_ID = 1;

    // ==================================
    //   STORAGE: LAYOUT OF V2, DO NOT REORDER
    // ==================================

    /// @notice Whether `registerOprfPeers` has completed. Sessions can only start once it is set.
    bool public isContractReady;

    /// @notice Whether an address is a key-generation admin, i.e. may start and abort sessions and delete keys.
    mapping(address => bool) public keygenAdmins;
    /// @notice The number of key-generation admins.
    uint256 public amountKeygenAdmins;

    /// @dev Placeholder that keeps the storage layout. Never read or written.
    /// @custom:oz-renamed-from keyGenVerifier
    address private __deprecated_keyGenVerifier;
    /// @notice The threshold of the setup.
    uint16 public threshold;
    /// @notice The number of parties of the setup.
    uint16 public numPeers;

    /// @dev The registered peer addresses, indexed by party id. `finalize` checks the signers against it.
    address[] internal peerAddresses;
    /// @dev The party id of every registered peer, for `getPartyIdForParticipant`.
    mapping(address => OprfKeyGen.OprfPeer) internal addressToPeer;

    /// @dev Placeholder that keeps the storage layout. Only its deleted marker is read, so that a key id deleted
    /// there can never be used again.
    /// @custom:oz-renamed-from runningKeyGens
    mapping(uint160 => OprfKeyGen.OprfKeyGenState) private __deprecated_runningKeyGens;

    /// @dev The registered OPRF keys by key id, including deleted ones and their active session.
    /// @custom:oz-renamed-from oprfKeyRegistry
    /// @custom:oz-retyped-from mapping(uint160 => OprfKeyGen.RegisteredOprfPublicKey)
    mapping(uint160 => IOprfKeyRegistryV3.OprfKey) internal oprfKeys;

    // ==================================
    //   STORAGE: ADDED IN V3, APPEND ONLY
    // ==================================

    /// @dev The id the next session gets. Never reset, so session ids are unique across all keys.
    uint32 internal nextSessionId;
    /// @dev Every session ever started, by session id. Ended sessions keep their final status for `getSession`.
    mapping(uint32 => IOprfKeyRegistryV3.Session) internal sessions;
    /// @dev The ids of the sessions that are neither registered nor aborted, for `getActiveSessions`.
    EnumerableSet.UintSet internal activeSessionIds;
    /// @dev Append-only list of the deleted key ids, read by the nodes to remove their shares.
    uint160[] internal deletedKeyIds;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a new deployment.
    /// @param _owner The owner of the registry.
    /// @param _keygenAdmin The first key-generation admin.
    /// @param _threshold The threshold of the setup, between 1 and `_numPeers`.
    /// @param _numPeers The number of parties of the setup, at most `MAX_PEERS`.
    function initialize(address _owner, address _keygenAdmin, uint16 _threshold, uint16 _numPeers)
        external
        reinitializer(2)
    {
        _requireValidSetup(_threshold, _numPeers);
        __Ownable_init(_owner);
        __Ownable2Step_init();
        __Pausable_init();
        _addKeyGenAdmin(_keygenAdmin);
        threshold = _threshold;
        numPeers = _numPeers;
        nextSessionId = FIRST_SESSION_ID;
    }

    /// @notice Stops `initKeyGen` and `initReshare`. Running sessions can still be finalized or aborted.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes `initKeyGen` and `initReshare`.
    function unpause() external onlyOwner {
        _unpause();
    }

    function _requireValidSetup(uint16 _threshold, uint16 _numPeers) internal pure {
        if (_numPeers > MAX_PEERS) revert IOprfKeyRegistryV3.TooManyPeers(_numPeers);
        if (_threshold == 0 || _threshold > _numPeers) {
            revert IOprfKeyRegistryV3.InvalidThreshold(_threshold, _numPeers);
        }
    }

    function _addKeyGenAdmin(address admin) internal {
        keygenAdmins[admin] = true;
        amountKeygenAdmins += 1;
        emit IOprfKeyRegistryV3.KeyGenAdminRegistered(admin);
    }

    function _authorizeUpgrade(address newImplementation) internal virtual override onlyOwner {}
}
