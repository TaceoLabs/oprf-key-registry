// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {BabyJubJub} from "@taceo/babyjubjub/BabyJubJub.sol";

/// @title OPRF Key Registry V3 interface
/// @notice The registry is the public starting and ending point of an off-chain key generation or reshare.
/// It starts a session, registers its result once every participant signed it, and lets the admin abort it.
/// No protocol message goes on-chain.
interface IOprfKeyRegistryV3 {
    // ==================================
    //              TYPES
    // ==================================

    /// @notice The state of a session. A session ends exactly once, either registered or aborted.
    enum SessionStatus {
        NONE,
        ACTIVE,
        REGISTERED,
        ABORTED
    }

    /// @notice Whether a session generates a new key or reshares an existing one.
    enum SessionKind {
        KEY_GEN,
        RESHARE
    }

    /// @notice A key generation or reshare run. Fits one storage slot. A session stays stored after it ends, so its
    /// status tells the nodes whether it was registered or aborted.
    /// @param oprfKeyId The OPRF key the session belongs to.
    /// @param producers Bitmask of the party ids that contribute: bit `i` is set iff party `i` is a producer.
    /// A key generation sets the bits of all parties. The registry supports at most 64 parties.
    /// @param kind Key generation or reshare.
    /// @param status The status of the session.
    struct Session {
        uint160 oprfKeyId;
        uint64 producers;
        SessionKind kind;
        SessionStatus status;
    }

    /// @notice An OPRF key.
    /// @param key The OPRF public key. Empty until a key generation is registered.
    /// @param epoch The id of the session that registered the current shares of the key. Epochs are not consecutive
    /// and do not start at 0, so consumers must treat the epoch as a label. A key that was registered before the
    /// upgrade to this version keeps the epoch it had, which is not a session id, until its first reshare.
    /// @param deleted Whether the key was deleted. A deleted key id can never be used again.
    /// @param activeSessionId The id of the active session of the key, or 0 if there is none.
    struct OprfKey {
        BabyJubJub.Affine key;
        uint32 epoch;
        bool deleted;
        uint32 activeSessionId;
    }

    /// @notice The result of a session, signed by every participant as EIP-712 typed data.
    /// @dev The domain is `EIP712Domain(uint256 chainId,address verifyingContract)` with the chain id and the
    /// address of the registry, without a name and a version. The signed type is
    /// `Result(uint32 sessionId,uint160 oprfKeyId,Affine oprfPublicKey,bytes32 transcriptHash)` with
    /// `Affine(uint256 x,uint256 y)`.
    /// @param sessionId The session the result belongs to.
    /// @param oprfKeyId The OPRF key of the session.
    /// @param oprfPublicKey The OPRF public key. For a reshare this is the registered key.
    /// @param transcriptHash The hash over the session context and the round 1 messages of all producers.
    struct Result {
        uint32 sessionId;
        uint160 oprfKeyId;
        BabyJubJub.Affine oprfPublicKey;
        bytes32 transcriptHash;
    }

    // ==================================
    //              EVENTS
    // ==================================

    /// @notice Emitted when `initKeyGen` starts a key generation.
    /// @param sessionId The id of the new session.
    /// @param oprfKeyId The OPRF key to generate.
    event KeyGenStarted(uint32 indexed sessionId, uint160 indexed oprfKeyId);

    /// @notice Emitted when `initReshare` starts a reshare.
    /// @param sessionId The id of the new session.
    /// @param oprfKeyId The OPRF key to reshare.
    /// @param producers Bitmask of the producing party ids.
    event ReshareStarted(uint32 indexed sessionId, uint160 indexed oprfKeyId, uint64 producers);

    /// @notice Emitted when `finalize` registers the result of a session.
    /// @param sessionId The id of the session.
    /// @param oprfKeyId The OPRF key of the session.
    event SessionRegistered(uint32 indexed sessionId, uint160 indexed oprfKeyId);

    /// @notice Emitted when `abort` ends a session without a result.
    /// @param sessionId The id of the session.
    /// @param oprfKeyId The OPRF key of the session.
    event SessionAborted(uint32 indexed sessionId, uint160 indexed oprfKeyId);

    /// @notice Emitted when `deleteKey` deletes a registered OPRF key.
    /// @param oprfKeyId The OPRF key that was deleted.
    event KeyDeleted(uint160 indexed oprfKeyId);

    /// @notice Emitted when `addKeyGenAdmin` grants an address key-generation admin permissions.
    /// @param admin The admin address that was registered.
    event KeyGenAdminRegistered(address indexed admin);

    /// @notice Emitted when `revokeKeyGenAdmin` removes an address's key-generation admin permissions.
    /// @param admin The admin address that was revoked.
    event KeyGenAdminRevoked(address indexed admin);

    /// @notice Emitted for each peer slot when `registerOprfPeers` changes the address occupying that party id.
    /// @param partyId The party id whose peer address changed.
    /// @param oldPeer The previous address, or the zero address on the first registration.
    /// @param newPeer The new address.
    event OprfPeerChanged(uint16 indexed partyId, address indexed oldPeer, address indexed newPeer);

    // ==================================
    //              ERRORS
    // ==================================

    /// @notice Thrown when the caller is not a key-generation admin.
    error OnlyAdmin();

    /// @notice Thrown when the contract has not completed `registerOprfPeers` yet.
    error NotReady();

    /// @notice Thrown when a session is started on a proxy that was upgraded to this version without running its
    /// initializer.
    error ImplementationNotInitialized();

    /// @notice Thrown when `registerOprfPeers` is called with a different number of addresses than `numPeers`.
    /// @param expectedParties The expected number of peer addresses.
    error UnexpectedAmountPeers(uint256 expectedParties);

    /// @notice Thrown when `registerOprfPeers` is called with duplicate addresses.
    error PartiesNotDistinct();

    /// @notice Thrown when a setup has more parties than the producer bitmask holds.
    /// @param numPeers The number of parties of the setup.
    error TooManyPeers(uint256 numPeers);

    /// @notice Thrown when a setup has a threshold of zero or above the number of parties.
    /// @param threshold The rejected threshold.
    /// @param numPeers The number of parties.
    error InvalidThreshold(uint16 threshold, uint16 numPeers);

    /// @notice Thrown when the upgrade is initialized with the session id 0, which is reserved.
    error InvalidFirstSessionId();

    /// @notice Thrown when a range of a list is reversed or exceeds the list.
    /// @param from The first index.
    /// @param to The index after the last one.
    error InvalidRange(uint256 from, uint256 to);

    /// @notice Thrown when an address is not a registered OPRF peer.
    error NotAParticipant();

    /// @notice Thrown when an OPRF key id is zero.
    error InvalidKeyId();

    /// @notice Thrown when an operation references an OPRF key that has no registered public key.
    /// @param id The unknown OPRF key id.
    error UnknownId(uint160 id);

    /// @notice Thrown when an operation references an OPRF key that was deleted.
    /// @param id The deleted OPRF key id.
    error DeletedId(uint160 id);

    /// @notice Thrown when `initKeyGen` is called for a key id that already has a public key.
    /// @param id The OPRF key id.
    error AlreadyRegistered(uint160 id);

    /// @notice Thrown when an operation needs a key, or for `registerOprfPeers` the whole registry, to have no active
    /// session.
    /// @param id The OPRF key id of the active session.
    /// @param sessionId The active session.
    error SessionActive(uint160 id, uint32 sessionId);

    /// @notice Thrown when an operation references a session that is not active.
    /// @param sessionId The session id.
    error SessionNotActive(uint32 sessionId);

    /// @notice Thrown when the producers of a reshare are not a set of exactly `threshold` registered parties.
    /// @param producers The rejected bitmask.
    error InvalidProducers(uint64 producers);

    /// @notice Thrown when the signatures of `finalize` are not exactly one valid signature per participant.
    error InvalidSignatures();

    /// @notice Thrown when the result of a reshare does not carry the registered public key.
    error PublicKeyMismatch();

    /// @notice Thrown when the result of a key generation carries the empty public key.
    error InvalidPublicKey();

    /// @notice Thrown when a result names another key than the one of its session.
    /// @param sessionId The session of the result.
    /// @param id The OPRF key id of the result.
    error KeyIdMismatch(uint32 sessionId, uint160 id);

    // ==================================
    //         OWNER FUNCTIONS
    // ==================================

    /// @notice Registers the OPRF peers and assigns party ids by position. Reverts while a session is active.
    /// @param peerAddresses The peer addresses, `numPeers` many and distinct.
    function registerOprfPeers(address[] calldata peerAddresses) external;

    /// @notice Grants key-generation admin permissions to an address.
    /// @param admin The admin address to register.
    function addKeyGenAdmin(address admin) external;

    /// @notice Revokes key-generation admin permissions from an address.
    /// @param admin The admin address to revoke.
    function revokeKeyGenAdmin(address admin) external;

    // ==================================
    //     MAINTENANCE FUNCTIONS (PAUSABLE)
    // ==================================

    /// @notice Stops `initKeyGen` and `initReshare`, for example during an incident or a maintenance window.
    /// Running sessions can still be finalized or aborted. Only the owner can call it.
    function pause() external;

    /// @notice Resumes `initKeyGen` and `initReshare`. Only the owner can call it.
    function unpause() external;

    /// @notice Whether the registry is paused, i.e. `initKeyGen` and `initReshare` revert.
    function paused() external view returns (bool);

    // ==================================
    //         ADMIN FUNCTIONS
    // ==================================

    /// @notice Starts a key generation for a new OPRF key id with all parties as producers.
    /// @param oprfKeyId The OPRF key id. Must be non-zero, unused and not deleted.
    /// @return sessionId The id of the new session.
    function initKeyGen(uint160 oprfKeyId) external returns (uint32 sessionId);

    /// @notice Starts a reshare of a registered key. The registry derives the producers: starting at party id
    /// `sessionId mod numPeers`, the next `threshold` party ids, wrapping around. This assumes that every party
    /// holds a share of the key.
    /// @param oprfKeyId The registered OPRF key id.
    /// @return sessionId The id of the new session.
    function initReshare(uint160 oprfKeyId) external returns (uint32 sessionId);

    /// @notice Starts a reshare of a registered key with explicit producers, for maintenance such as replacing
    /// a node operator.
    /// @param oprfKeyId The registered OPRF key id.
    /// @param producers Bitmask of the producing party ids. Exactly `threshold` bits within `numPeers` must be set.
    /// @return sessionId The id of the new session.
    function initReshare(uint160 oprfKeyId, uint64 producers) external returns (uint32 sessionId);

    /// @notice Ends an active session without a result by setting it to `ABORTED`. The key id can be started again
    /// with a new session.
    /// @param sessionId The active session to abort.
    function abort(uint32 sessionId) external;

    /// @notice Deletes a registered OPRF key. Reverts for an unknown or deleted key, and while a session of the
    /// key is active. The key id is appended to the deletion list and can never be used again.
    /// @param oprfKeyId The OPRF key id to delete.
    function deleteKey(uint160 oprfKeyId) external;

    // ==================================
    //         PUBLIC FUNCTIONS
    // ==================================

    /// @notice Registers the result of an active session. The signatures are the authorization, so anyone who holds
    /// them can call this. A key generation registers the public key of the result. A reshare keeps the key, so its
    /// result must carry the registered one. Sets the epoch of the key to the session id and sets the session to
    /// `REGISTERED`.
    /// @param result The result of the session.
    /// @param signatures One EIP-712 signature over `result` per registered participant, in party id order.
    function finalize(Result calldata result, bytes[] calldata signatures) external;

    // ==================================
    //              VIEWS
    // ==================================

    /// @notice Returns a session, including one that has ended.
    /// @param sessionId The session id.
    /// @return The session. Its status is `NONE` for an id that was never used.
    function getSession(uint32 sessionId) external view returns (Session memory);

    /// @notice Returns all active sessions. Only key-gen admins start sessions and a key has at most one active
    /// session, so the set stays small.
    /// @return sessionIds The ids of the active sessions, in no particular order.
    /// @return sessions The sessions, in the order of `sessionIds`.
    function getActiveSessions() external view returns (uint32[] memory sessionIds, Session[] memory sessions);

    /// @notice Returns the OPRF public key of a registered key.
    /// @param oprfKeyId The OPRF key id.
    function getOprfPublicKey(uint160 oprfKeyId) external view returns (BabyJubJub.Affine memory);

    /// @notice Returns a registered key: its OPRF public key, its epoch and the id of its active session.
    /// @param oprfKeyId The OPRF key id.
    /// @return The registered key. It is never marked as deleted, since a deleted key reverts with `DeletedId`.
    function getOprfPublicKeyAndEpoch(uint160 oprfKeyId) external view returns (OprfKey memory);

    /// @notice The id the next session gets. Session ids are unique across all keys and never reset.
    function nextSessionId() external view returns (uint32);

    /// @notice The number of entries in the append-only list of deleted key ids.
    /// @dev The list holds the keys deleted with `deleteKey`. On a deployment that was upgraded to this version,
    /// keys deleted before the upgrade are not listed.
    function deletedKeyCount() external view returns (uint256);

    /// @notice Returns a range of the list of deleted key ids.
    /// @param from The first index.
    /// @param to The index after the last one. Must not exceed `deletedKeyCount()`.
    function getDeletedKeyIds(uint256 from, uint256 to) external view returns (uint160[] memory);

    /// @notice Returns the registered peer addresses, indexed by party id.
    function getPeerAddresses() external view returns (address[] memory);

    /// @notice Returns the party id of a registered OPRF peer. Reverts with `NotAParticipant` otherwise.
    /// @param participant The peer address.
    function getPartyIdForParticipant(address participant) external view returns (uint256);

    /// @notice Whether the contract is ready, i.e. `registerOprfPeers` has completed.
    function isContractReady() external view returns (bool);

    /// @notice Returns whether the given address is a key-generation admin.
    /// @param admin The address to check.
    function keygenAdmins(address admin) external view returns (bool);

    /// @notice The number of key-generation admins.
    function amountKeygenAdmins() external view returns (uint256);

    /// @notice The threshold of the setup.
    function threshold() external view returns (uint16);

    /// @notice The number of parties of the setup.
    function numPeers() external view returns (uint16);
}
