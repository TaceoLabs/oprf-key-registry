// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {BabyJubJub} from "@taceo/babyjubjub/BabyJubJub.sol";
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
/// - `_oprfKeys` extends the registered key of V2 within the slot of its epoch by the deleted marker and the id of
///   the active session of the key.
/// - Adds the session counter, the sessions, the index of the active sessions and the append-only list of deleted
///   key ids.
/// - Adds a pause switch for the owner (`PausableUpgradeable`, namespaced storage): while paused, `initKeyGen` and
///   `initReshare` revert. Running sessions can still be finalized or aborted.
/// - Registers a result with `finalize`, which checks one EIP-712 signature per registered peer and needs no curve
///   arithmetic. The registry therefore links no library.
/// - Adds `initializeV3` for the upgrade of a V2 deployment (`reinitializer(2)`). There is no initializer for a
///   fresh proxy: a new deployment is initialized as V2 and then upgraded, like an existing one.
/// @custom:oz-upgrades-from OprfKeyRegistryV2
contract UnreleasedOprfKeyRegistryV3 is Initializable, Ownable2StepUpgradeable, PausableUpgradeable, UUPSUpgradeable {
    using EnumerableSet for EnumerableSet.UintSet;

    /// @notice The most parties the registry supports, the width of the producer bitmask of a session.
    uint16 public constant MAX_PEERS = 64;

    // The EIP-712 types of the result that the peers sign. The domain has no name and no version, so that a
    // signature stays valid across upgrades of the registry.
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(uint256 chainId,address verifyingContract)");
    bytes32 internal constant AFFINE_TYPEHASH = keccak256("Affine(uint256 x,uint256 y)");
    bytes32 internal constant RESULT_TYPEHASH = keccak256(
        "Result(uint32 sessionId,uint160 oprfKeyId,Affine oprfPublicKey,bytes32 transcriptHash)Affine(uint256 x,uint256 y)"
    );

    // ==================================
    //   STORAGE: LAYOUT OF V2, DO NOT REORDER
    // ==================================

    /// @dev Whether `registerOprfPeers` has completed.
    /// @custom:oz-renamed-from isContractReady
    bool internal _isContractReady;

    /// @dev The key-generation admins.
    /// @custom:oz-renamed-from keygenAdmins
    mapping(address => bool) internal _keygenAdmins;
    /// @dev The number of key-generation admins.
    /// @custom:oz-renamed-from amountKeygenAdmins
    uint256 internal _amountKeygenAdmins;

    /// @dev Placeholder that keeps the storage layout. Never read or written.
    /// @custom:oz-renamed-from keyGenVerifier
    address private __deprecated_keyGenVerifier;
    /// @dev The threshold of the setup.
    /// @custom:oz-renamed-from threshold
    uint16 internal _threshold;
    /// @dev The number of parties of the setup.
    /// @custom:oz-renamed-from numPeers
    uint16 internal _numPeers;

    /// @dev The registered peer addresses, indexed by party id. `finalize` checks the signers against it.
    /// @custom:oz-renamed-from peerAddresses
    address[] internal _peerAddresses;
    /// @dev The party id of every registered peer, for `getPartyIdForParticipant`.
    /// @custom:oz-renamed-from addressToPeer
    mapping(address => OprfKeyGen.OprfPeer) internal _addressToPeer;

    /// @dev Placeholder that keeps the storage layout. Only its deleted marker is read, so that a key id deleted
    /// there can never be used again.
    /// @custom:oz-renamed-from runningKeyGens
    mapping(uint160 => OprfKeyGen.OprfKeyGenState) private __deprecated_runningKeyGens;

    /// @dev The state of every OPRF key id: the registered public key with its epoch, the deleted marker and the id
    /// of the active session.
    /// @custom:oz-renamed-from oprfKeyRegistry
    /// @custom:oz-retyped-from mapping(uint160 => OprfKeyGen.RegisteredOprfPublicKey)
    mapping(uint160 => IOprfKeyRegistryV3.OprfKey) internal _oprfKeys;

    // ==================================
    //   STORAGE: ADDED IN V3, APPEND ONLY
    // ==================================

    /// @dev The id the next session gets. Never reset, so session ids are unique across all keys.
    uint32 internal _nextSessionId;
    /// @dev Every session ever started, by session id. Ended sessions keep their final status for `getSession`.
    mapping(uint32 => IOprfKeyRegistryV3.Session) internal _sessions;
    /// @dev The ids of the sessions that are neither registered nor aborted, for `getActiveSessions`.
    EnumerableSet.UintSet internal _activeSessionIds;
    /// @dev Append-only list of the key ids deleted by this version, read by the nodes to remove their shares.
    /// Keys deleted under V2 are not listed, `_isDeletedUnderV2` recognizes them.
    uint160[] internal _deletedKeyIds;

    // ==================================
    //             MODIFIERS
    // ==================================

    modifier onlyAdmin() {
        _requireAdmin();
        _;
    }

    // ==================================
    //    CONSTRUCTOR AND INITIALIZER
    // ==================================

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes the upgrade of a V2 deployment. Call it through `upgradeToAndCall` as the owner.
    /// Reverts for a deployment whose threshold or number of parties this version does not support.
    /// @param firstSessionId The id of the first session, 1 for a new deployment. Must be above the highest epoch
    /// in use, since the id of a session becomes the epoch of its key. This is not checked: keys are not enumerable.
    /// @dev Does not initialize `Ownable` on purpose: the owner was set when the proxy was initialized as V1, and
    /// this function is restricted to that owner.
    /// @custom:oz-upgrades-validate-as-initializer
    /// @custom:oz-upgrades-unsafe-allow missing-initializer-call
    function initializeV3(uint32 firstSessionId) external reinitializer(2) onlyOwner {
        if (firstSessionId == 0) revert IOprfKeyRegistryV3.InvalidFirstSessionId();
        _requireValidSetup();
        __Pausable_init();
        _nextSessionId = firstSessionId;
    }

    // ==================================
    //          OWNER FUNCTIONS
    // ==================================

    /// @notice Registers the OPRF peers and assigns party ids by position. Reverts while a session is active.
    /// @param peerAddresses The peer addresses, `numPeers` many and distinct.
    function registerOprfPeers(address[] calldata peerAddresses) external onlyOwner {
        _requireNoActiveSessions();
        _requireValidPeers(peerAddresses);
        _emitChangedPeers(peerAddresses);
        _replacePeers(peerAddresses);
        _isContractReady = true;
    }

    /// @notice Grants key-generation admin permissions to an address.
    /// @param admin The admin address to register.
    function addKeyGenAdmin(address admin) external onlyOwner {
        if (_keygenAdmins[admin]) return;
        _keygenAdmins[admin] = true;
        ++_amountKeygenAdmins;
        emit IOprfKeyRegistryV3.KeyGenAdminRegistered(admin);
    }

    /// @notice Revokes key-generation admin permissions from an address.
    /// @param admin The admin address to revoke.
    function revokeKeyGenAdmin(address admin) external onlyOwner {
        if (!_keygenAdmins[admin]) return;
        delete _keygenAdmins[admin];
        --_amountKeygenAdmins;
        emit IOprfKeyRegistryV3.KeyGenAdminRevoked(admin);
    }

    /// @notice Stops `initKeyGen` and `initReshare`, for example during an incident or a maintenance window.
    /// Running sessions can still be finalized or aborted.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes `initKeyGen` and `initReshare`.
    function unpause() external onlyOwner {
        _unpause();
    }

    // ==================================
    //          ADMIN FUNCTIONS
    // ==================================

    /// @notice Starts a key generation for a new OPRF key id with all parties as producers.
    /// @param oprfKeyId The OPRF key id. Must be non-zero, unused and not deleted.
    /// @return sessionId The id of the new session.
    function initKeyGen(uint160 oprfKeyId) external onlyAdmin whenNotPaused returns (uint32 sessionId) {
        _requireReady();
        _requireUnusedKeyId(oprfKeyId);
        sessionId = _startSession(oprfKeyId, IOprfKeyRegistryV3.SessionKind.KEY_GEN, _allParties());
        emit IOprfKeyRegistryV3.KeyGenStarted(sessionId, oprfKeyId);
    }

    /// @notice Starts a reshare of a registered key. The registry derives the producers: starting at party id
    /// `sessionId mod numPeers`, the next `threshold` party ids, wrapping around. This assumes that every party
    /// holds a share of the key.
    /// @param oprfKeyId The registered OPRF key id.
    /// @return sessionId The id of the new session.
    function initReshare(uint160 oprfKeyId) external onlyAdmin whenNotPaused returns (uint32 sessionId) {
        _requireReady();
        return _startReshare(oprfKeyId, _deriveProducers(_nextSessionId));
    }

    /// @notice Starts a reshare of a registered key with explicit producers, for maintenance such as replacing
    /// a node operator.
    /// @param oprfKeyId The registered OPRF key id.
    /// @param producers Bitmask of the producing party ids. Exactly `threshold` bits within `numPeers` must be set.
    /// @return sessionId The id of the new session.
    function initReshare(uint160 oprfKeyId, uint64 producers)
        external
        onlyAdmin
        whenNotPaused
        returns (uint32 sessionId)
    {
        _requireReady();
        _requireValidProducers(producers);
        return _startReshare(oprfKeyId, producers);
    }

    /// @notice Ends an active session without a result by setting it to `ABORTED`. The key id can be started again
    /// with a new session.
    /// @param sessionId The active session to abort.
    function abort(uint32 sessionId) external onlyAdmin {
        IOprfKeyRegistryV3.Session storage session = _getActiveSession(sessionId);
        _endSession(sessionId, session, IOprfKeyRegistryV3.SessionStatus.ABORTED);
        emit IOprfKeyRegistryV3.SessionAborted(sessionId, session.oprfKeyId);
    }

    /// @notice Deletes a registered OPRF key. Reverts for an unknown or deleted key, and while a session of the
    /// key is active. The key id is appended to the deletion list and can never be used again.
    /// @param oprfKeyId The OPRF key id to delete.
    function deleteKey(uint160 oprfKeyId) external onlyAdmin {
        IOprfKeyRegistryV3.OprfKey storage registered = _getRegisteredKey(oprfKeyId);
        _requireNoActiveSession(oprfKeyId, registered.activeSessionId);
        _markDeleted(oprfKeyId);
        emit IOprfKeyRegistryV3.KeyDeleted(oprfKeyId);
    }

    // ==================================
    //          PUBLIC FUNCTIONS
    // ==================================

    /// @notice Registers the result of an active session. The signatures are the authorization, so anyone who holds
    /// them can call this. A key generation registers the public key of the result. A reshare keeps the key, so its
    /// result must carry the registered one. Sets the epoch of the key to the session id and sets the session to
    /// `REGISTERED`.
    /// @param result The result of the session.
    /// @param signatures One EIP-712 signature over `result` per registered participant, in party id order.
    function finalize(IOprfKeyRegistryV3.Result calldata result, bytes[] calldata signatures) external {
        IOprfKeyRegistryV3.Session storage session = _getActiveSession(result.sessionId);
        _requireKeyOfSession(result, session.oprfKeyId);
        _requireValidPublicKey(result, session.kind);
        _requireSignedByAllPeers(_hashResult(result), signatures);
        _registerKey(result, session.kind);
        _endSession(result.sessionId, session, IOprfKeyRegistryV3.SessionStatus.REGISTERED);
        emit IOprfKeyRegistryV3.SessionRegistered(result.sessionId, result.oprfKeyId);
    }

    // ==================================
    //               VIEWS
    // ==================================

    /// @notice Returns a session, including one that has ended.
    /// @param sessionId The session id.
    /// @return The session. Its status is `NONE` for an id that was never used.
    function getSession(uint32 sessionId) external view returns (IOprfKeyRegistryV3.Session memory) {
        return _sessions[sessionId];
    }

    /// @notice Returns all active sessions. Only key-gen admins start sessions and a key has at most one active
    /// session, so the set stays small.
    /// @return sessionIds The ids of the active sessions, in no particular order.
    /// @return sessions The sessions, in the order of `sessionIds`.
    function getActiveSessions()
        external
        view
        returns (uint32[] memory sessionIds, IOprfKeyRegistryV3.Session[] memory sessions)
    {
        uint256 count = _activeSessionIds.length();
        sessionIds = new uint32[](count);
        sessions = new IOprfKeyRegistryV3.Session[](count);
        for (uint256 i = 0; i < count; ++i) {
            uint32 sessionId = SafeCast.toUint32(_activeSessionIds.at(i));
            sessionIds[i] = sessionId;
            sessions[i] = _sessions[sessionId];
        }
    }

    /// @notice Returns the OPRF public key of a registered key.
    /// @param oprfKeyId The OPRF key id.
    function getOprfPublicKey(uint160 oprfKeyId) external view returns (BabyJubJub.Affine memory) {
        return _getRegisteredKey(oprfKeyId).key;
    }

    /// @notice Returns a registered key: its OPRF public key, its epoch and the id of its active session.
    /// @param oprfKeyId The OPRF key id.
    /// @return The registered key. It is never marked as deleted, since a deleted key reverts with `DeletedId`.
    function getOprfPublicKeyAndEpoch(uint160 oprfKeyId) external view returns (IOprfKeyRegistryV3.OprfKey memory) {
        return _getRegisteredKey(oprfKeyId);
    }

    /// @notice The id the next session gets. Session ids are unique across all keys and never reset.
    function nextSessionId() external view returns (uint32) {
        return _nextSessionId;
    }

    /// @notice The number of entries in the append-only list of deleted key ids.
    /// @dev The list holds the keys deleted with `deleteKey`. On a deployment that was upgraded to this version,
    /// keys deleted before the upgrade are not listed.
    function deletedKeyCount() external view returns (uint256) {
        return _deletedKeyIds.length;
    }

    /// @notice Returns a range of the list of deleted key ids.
    /// @param from The first index.
    /// @param to The index after the last one. Must not exceed `deletedKeyCount()`.
    function getDeletedKeyIds(uint256 from, uint256 to) external view returns (uint160[] memory ids) {
        if (from > to || to > _deletedKeyIds.length) revert IOprfKeyRegistryV3.InvalidRange(from, to);
        ids = new uint160[](to - from);
        for (uint256 i = 0; i < ids.length; ++i) {
            ids[i] = _deletedKeyIds[from + i];
        }
    }

    /// @notice Returns the registered peer addresses, indexed by party id.
    function getPeerAddresses() external view returns (address[] memory) {
        return _peerAddresses;
    }

    /// @notice Returns the party id of a registered OPRF peer. Reverts with `NotAParticipant` otherwise.
    /// @param participant The peer address.
    function getPartyIdForParticipant(address participant) external view returns (uint256) {
        OprfKeyGen.OprfPeer memory peer = _addressToPeer[participant];
        if (!peer.isParticipant) revert IOprfKeyRegistryV3.NotAParticipant();
        return peer.partyId;
    }

    /// @notice Whether the contract is ready, i.e. `registerOprfPeers` has completed.
    function isContractReady() external view returns (bool) {
        return _isContractReady;
    }

    /// @notice Returns whether the given address is a key-generation admin.
    /// @param admin The address to check.
    function keygenAdmins(address admin) external view returns (bool) {
        return _keygenAdmins[admin];
    }

    /// @notice The number of key-generation admins.
    function amountKeygenAdmins() external view returns (uint256) {
        return _amountKeygenAdmins;
    }

    /// @notice The threshold of the setup.
    function threshold() external view returns (uint16) {
        return _threshold;
    }

    /// @notice The number of parties of the setup.
    function numPeers() external view returns (uint16) {
        return _numPeers;
    }

    // ==================================
    //         INTERNAL FUNCTIONS
    // ==================================

    /// @dev Checks the stored threshold and number of parties. The producer bitmask of a session relies on it.
    function _requireValidSetup() internal view {
        if (_numPeers > MAX_PEERS) revert IOprfKeyRegistryV3.TooManyPeers(_numPeers);
        if (_threshold == 0 || _threshold > _numPeers) {
            revert IOprfKeyRegistryV3.InvalidThreshold(_threshold, _numPeers);
        }
    }

    /// @dev The participants of a running session must not change, since all of them have to sign its result.
    function _requireNoActiveSessions() internal view {
        if (_activeSessionIds.length() == 0) return;
        uint32 sessionId = SafeCast.toUint32(_activeSessionIds.at(0));
        revert IOprfKeyRegistryV3.SessionActive(_sessions[sessionId].oprfKeyId, sessionId);
    }

    function _requireValidPeers(address[] calldata peerAddresses) internal view {
        if (peerAddresses.length != _numPeers) revert IOprfKeyRegistryV3.UnexpectedAmountPeers(_numPeers);
        if (!_isDistinct(peerAddresses)) revert IOprfKeyRegistryV3.PartiesNotDistinct();
    }

    function _isDistinct(address[] calldata addresses) internal pure returns (bool) {
        for (uint256 i = 0; i < addresses.length; ++i) {
            for (uint256 j = i + 1; j < addresses.length; ++j) {
                if (addresses[i] == addresses[j]) return false;
            }
        }
        return true;
    }

    /// @dev Emits for every party id whose address changes. Must run before the peers are replaced.
    function _emitChangedPeers(address[] calldata peerAddresses) internal {
        uint256 registeredCount = _peerAddresses.length;
        for (uint16 partyId = 0; partyId < peerAddresses.length; ++partyId) {
            address oldPeer = partyId < registeredCount ? _peerAddresses[partyId] : address(0);
            address newPeer = peerAddresses[partyId];
            if (oldPeer != newPeer) emit IOprfKeyRegistryV3.OprfPeerChanged(partyId, oldPeer, newPeer);
        }
    }

    function _replacePeers(address[] calldata peerAddresses) internal {
        for (uint256 i = 0; i < _peerAddresses.length; ++i) {
            delete _addressToPeer[_peerAddresses[i]];
        }
        for (uint16 partyId = 0; partyId < peerAddresses.length; ++partyId) {
            _addressToPeer[peerAddresses[partyId]] = OprfKeyGen.OprfPeer({isParticipant: true, partyId: partyId});
        }
        _peerAddresses = peerAddresses;
    }

    function _requireAdmin() internal view {
        if (!_keygenAdmins[msg.sender]) revert IOprfKeyRegistryV3.OnlyAdmin();
    }

    /// @dev A session needs a session counter and registered peers. A proxy that was upgraded without
    /// `initializeV3` has no session counter, so its first session would get the reserved session id 0.
    function _requireReady() internal view {
        if (_nextSessionId == 0) revert IOprfKeyRegistryV3.ImplementationNotInitialized();
        if (!_isContractReady) revert IOprfKeyRegistryV3.NotReady();
    }

    function _requireUnusedKeyId(uint160 oprfKeyId) internal view {
        if (oprfKeyId == 0) revert IOprfKeyRegistryV3.InvalidKeyId();
        if (_isDeleted(oprfKeyId)) revert IOprfKeyRegistryV3.DeletedId(oprfKeyId);
        IOprfKeyRegistryV3.OprfKey storage registered = _oprfKeys[oprfKeyId];
        if (_hasPublicKey(registered)) revert IOprfKeyRegistryV3.AlreadyRegistered(oprfKeyId);
        _requireNoActiveSession(oprfKeyId, registered.activeSessionId);
    }

    function _requireValidProducers(uint64 producers) internal view {
        if (producers & ~_allParties() != 0 || _countParties(producers) != _threshold) {
            revert IOprfKeyRegistryV3.InvalidProducers(producers);
        }
    }

    function _startReshare(uint160 oprfKeyId, uint64 producers) internal returns (uint32 sessionId) {
        IOprfKeyRegistryV3.OprfKey storage registered = _getRegisteredKey(oprfKeyId);
        _requireNoActiveSession(oprfKeyId, registered.activeSessionId);
        sessionId = _startSession(oprfKeyId, IOprfKeyRegistryV3.SessionKind.RESHARE, producers);
        emit IOprfKeyRegistryV3.ReshareStarted(sessionId, oprfKeyId, producers);
    }

    function _requireNoActiveSession(uint160 oprfKeyId, uint32 activeSessionId) internal pure {
        if (activeSessionId != 0) revert IOprfKeyRegistryV3.SessionActive(oprfKeyId, activeSessionId);
    }

    function _startSession(uint160 oprfKeyId, IOprfKeyRegistryV3.SessionKind kind, uint64 producers)
        internal
        returns (uint32 sessionId)
    {
        sessionId = _nextSessionId++;
        _sessions[sessionId] =
            IOprfKeyRegistryV3.Session(oprfKeyId, producers, kind, IOprfKeyRegistryV3.SessionStatus.ACTIVE);
        _activeSessionIds.add(sessionId);
        _oprfKeys[oprfKeyId].activeSessionId = sessionId;
    }

    /// @dev The bitmask with the bit of every party set.
    function _allParties() internal view returns (uint64) {
        return type(uint64).max >> (MAX_PEERS - _numPeers);
    }

    /// @dev The `threshold` parties that follow party `sessionId mod numPeers`, wrapping around.
    function _deriveProducers(uint32 sessionId) internal view returns (uint64 producers) {
        uint64 first = sessionId % _numPeers;
        for (uint64 i = 0; i < _threshold; ++i) {
            producers |= uint64(1) << ((first + i) % _numPeers);
        }
    }

    function _countParties(uint64 parties) internal pure returns (uint256 count) {
        // Clears the lowest set bit with every step.
        for (; parties != 0; parties &= parties - 1) {
            ++count;
        }
    }

    function _getActiveSession(uint32 sessionId) internal view returns (IOprfKeyRegistryV3.Session storage session) {
        session = _sessions[sessionId];
        if (session.status != IOprfKeyRegistryV3.SessionStatus.ACTIVE) {
            revert IOprfKeyRegistryV3.SessionNotActive(sessionId);
        }
    }

    function _endSession(
        uint32 sessionId,
        IOprfKeyRegistryV3.Session storage session,
        IOprfKeyRegistryV3.SessionStatus status
    ) internal {
        session.status = status;
        _activeSessionIds.remove(sessionId);
        _oprfKeys[session.oprfKeyId].activeSessionId = 0;
    }

    function _requireKeyOfSession(IOprfKeyRegistryV3.Result calldata result, uint160 oprfKeyId) internal pure {
        if (result.oprfKeyId != oprfKeyId) {
            revert IOprfKeyRegistryV3.KeyIdMismatch(result.sessionId, result.oprfKeyId);
        }
    }

    function _requireValidPublicKey(IOprfKeyRegistryV3.Result calldata result, IOprfKeyRegistryV3.SessionKind kind)
        internal
        view
    {
        if (kind == IOprfKeyRegistryV3.SessionKind.KEY_GEN) {
            _requireValidGeneratedKey(result.oprfPublicKey);
        } else {
            _requireRegisteredPublicKey(result);
        }
    }

    /// @dev A key generation must not register the empty key, which stands for "no key". The key is otherwise
    /// opaque to the registry: that it is a valid public key is the responsibility of the peers that signed it.
    function _requireValidGeneratedKey(BabyJubJub.Affine calldata publicKey) internal pure {
        if (publicKey.x == 0 && publicKey.y == 0) revert IOprfKeyRegistryV3.InvalidPublicKey();
    }

    /// @dev A reshare keeps the key, so its result must carry the registered one. This is the only place where the
    /// outcome of a reshare is compared with the registry before the nodes replace their shares.
    function _requireRegisteredPublicKey(IOprfKeyRegistryV3.Result calldata result) internal view {
        BabyJubJub.Affine storage registered = _oprfKeys[result.oprfKeyId].key;
        if (result.oprfPublicKey.x != registered.x || result.oprfPublicKey.y != registered.y) {
            revert IOprfKeyRegistryV3.PublicKeyMismatch();
        }
    }

    /// @dev Requires exactly one valid signature per registered peer, in party id order.
    function _requireSignedByAllPeers(bytes32 digest, bytes[] calldata signatures) internal view {
        uint256 peerCount = _peerAddresses.length;
        bool signedByAll = signatures.length == peerCount;
        for (uint256 partyId = 0; signedByAll && partyId < peerCount; ++partyId) {
            signedByAll = _isSignedBy(_peerAddresses[partyId], digest, signatures[partyId]);
        }
        if (!signedByAll) revert IOprfKeyRegistryV3.InvalidSignatures();
    }

    /// @dev A failed recovery yields the zero address. The error is checked as well, so that it never counts as the
    /// signature of a peer that was registered with the zero address.
    function _isSignedBy(address signer, bytes32 digest, bytes calldata signature) internal pure returns (bool) {
        (address recovered, ECDSA.RecoverError recoverError,) = ECDSA.tryRecoverCalldata(digest, signature);
        return recoverError == ECDSA.RecoverError.NoError && recovered == signer;
    }

    /// @dev The EIP-712 digest of a result under the domain of this registry.
    function _hashResult(IOprfKeyRegistryV3.Result calldata result) internal view returns (bytes32) {
        bytes32 publicKeyHash = keccak256(abi.encode(AFFINE_TYPEHASH, result.oprfPublicKey.x, result.oprfPublicKey.y));
        bytes32 resultHash = keccak256(
            abi.encode(RESULT_TYPEHASH, result.sessionId, result.oprfKeyId, publicKeyHash, result.transcriptHash)
        );
        return MessageHashUtils.toTypedDataHash(_domainSeparator(), resultHash);
    }

    /// @dev Computed on every call: behind a proxy `address(this)` is the proxy, and the chain id changes on a fork.
    function _domainSeparator() internal view returns (bytes32) {
        return keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, address(this)));
    }

    /// @dev The id of the session becomes the epoch of the key. Only a key generation stores a public key.
    function _registerKey(IOprfKeyRegistryV3.Result calldata result, IOprfKeyRegistryV3.SessionKind kind) internal {
        IOprfKeyRegistryV3.OprfKey storage registered = _oprfKeys[result.oprfKeyId];
        if (kind == IOprfKeyRegistryV3.SessionKind.KEY_GEN) registered.key = result.oprfPublicKey;
        registered.epoch = result.sessionId;
    }

    /// @dev Clears the public key and the epoch, so that only the deleted marker remains of the key.
    function _markDeleted(uint160 oprfKeyId) internal {
        delete _oprfKeys[oprfKeyId];
        _oprfKeys[oprfKeyId].deleted = true;
        _deletedKeyIds.push(oprfKeyId);
    }

    function _getRegisteredKey(uint160 oprfKeyId) internal view returns (IOprfKeyRegistryV3.OprfKey storage) {
        if (_isDeleted(oprfKeyId)) revert IOprfKeyRegistryV3.DeletedId(oprfKeyId);
        IOprfKeyRegistryV3.OprfKey storage registered = _oprfKeys[oprfKeyId];
        if (!_hasPublicKey(registered)) revert IOprfKeyRegistryV3.UnknownId(oprfKeyId);
        return registered;
    }

    /// @dev The empty point stands for "no key": a key id has a public key once its key generation is registered.
    function _hasPublicKey(IOprfKeyRegistryV3.OprfKey storage registered) internal view returns (bool) {
        return registered.key.x != 0 || registered.key.y != 0;
    }

    function _isDeleted(uint160 oprfKeyId) internal view returns (bool) {
        return _oprfKeys[oprfKeyId].deleted || _isDeletedUnderV2(oprfKeyId);
    }

    function _isDeletedUnderV2(uint160 oprfKeyId) internal view returns (bool) {
        return __deprecated_runningKeyGens[oprfKeyId].currentRound == OprfKeyGen.Round.DELETED;
    }

    ////////////////////////////////////////////////////////////
    //                    Upgrade Authorization               //
    ////////////////////////////////////////////////////////////

    /// @dev Authorizes the upgrade to a new implementation. Only the owner can upgrade.
    /// @param newImplementation The address of the new implementation contract.
    function _authorizeUpgrade(address newImplementation) internal virtual override onlyOwner {}

    // There is intentionally no storage gap. A later version either inherits this contract and appends its state,
    // or re-declares this storage layout slot by slot and appends its state after it (see RELEASING.md). The upgrade
    // validation proves that the layouts match.
}
