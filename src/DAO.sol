// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";

/// @dev Fee type
enum PlatformFeeType {
    MANUAL,
    AUTOMATION
}

/// @dev Single fee option structure
struct PlatformFeePercentDetails {
    PlatformFeeType feeType;
    uint16 percent;
}

/// @dev Fee change proposal data
struct SetPlatformFeeByTypeOptions {
    PlatformFeePercentDetails[] platformFeePercentsByTypes;
    PlatformFeePercentDetails[] referralSystemRoyaltiesPercentsByTypes;
}

interface IPlatformManagement {
    function isCompanyProtocol(address companyContract) external view returns (bool);

    function setPlatformFeesByTypes(SetPlatformFeeByTypeOptions memory options) external;
}

/**
 * @author lotos
 * @title The implementation of the IDAO interface
 * @notice This contract allows to manage DAO functionalities
 * @custom:security-contact owner@lotos.io
 */
contract DAO is Initializable, OwnableUpgradeable, ReentrancyGuardUpgradeable, PausableUpgradeable, UUPSUpgradeable {
    using SafeERC20 for IERC20;
    using ECDSA for bytes32;

    /// @custom:storage-location erc7201:dao.voting.main
    struct DAOVotingStorage {
        // Governance token (LTS)
        IERC20 ltsToken;
        // Sending contract address
        address sendingContract;
        // Signer for voting power verification
        address votingPowerSigner;
        // Execution timelock delay in seconds
        uint256 timelockDelay;
        // Voting period in seconds
        uint256 votingPeriod;
        // Quorum requirement
        uint256 quorum;
        // Minimal quorum requirement
        uint256 minQuorum;
        // Trusted company data storage
        string textData;
        // Distribution percentages for three pools (sum must not exceed 100%)
        uint8 buybackPercentage;
        uint8 liquidityPercentage;
        uint8 developmentPercentage;
        // Pool balances for each token
        mapping(address => uint256) buybackBalances;
        mapping(address => uint256) liquidityBalances;
        mapping(address => uint256) developmentBalances;
        // Proposal storage
        mapping(uint256 => Proposal) proposals;
        uint256 proposalCounter;
        // Voting records
        mapping(uint256 => mapping(address => bool)) hasVoted;
        mapping(uint256 => mapping(address => uint256)) votingPowerUsed;
        // Nonces for signature verification
        mapping(address => uint256) nonces;
    }

    // keccak256(abi.encode(uint256(keccak256("dao.voting.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant DAOVotingStorageLocation =
        0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcd00;

    function _authorizeUpgrade(address) internal override {}

    function _getDAOVotingStorage() private pure returns (DAOVotingStorage storage $) {
        assembly {
            $.slot := DAOVotingStorageLocation
        }
    }

    enum ProposalType {
        TOKEN_TRANSFER, // Send tokens to an address
        DISTRIBUTION_CHANGE, // Change distribution percentages
        TEXT_DATA_CHANGE, // Update text data
        QUORUM_CHANGE, // Change quorum requirement
        FEES_CHANGE // Change fee in platform manager contract

    }

    /// @dev Proposal status
    enum ProposalStatus {
        ACTIVE,
        DEFEATED,
        SUCCEEDED,
        QUEUED,
        EXECUTED
    }

    /// @dev Proposal structure
    struct Proposal {
        uint256 id;
        string title;
        string description;
        address proposer;
        ProposalType proposalType;
        uint256 startTimestamp;
        uint256 endTimestamp;
        uint256 timelockEnd;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        ProposalStatus status;
        bytes proposalData; // Encoded proposal-specific data
        bool executed;
    }

    /// @dev Voting choice
    enum VoteChoice {
        AGAINST,
        FOR,
        ABSTAIN
    }

    /// @dev Pool identifier
    enum PoolType {
        BUYBACK, // Pool 1 - Buyback
        LIQUIDITY, // Pool 2 - Liquidity
        DEVELOPMENT // Pool 3 - Development

    }

    /// @dev Token transfer proposal data
    struct TokenTransferData {
        address token;
        address recipient;
        uint256 amount;
        PoolType fromPool; // Ignored for LTS token transfers
    }

    /// @dev Distribution change proposal data
    struct DistributionChangeData {
        uint8 newBuybackPercentage;
        uint8 newLiquidityPercentage;
        uint8 newDevelopmentPercentage;
    }

    /// @dev Text data change proposal data
    struct TextDataChangeData {
        string newTextData;
    }

    /// @dev Quorum change proposal data
    struct QuorumChangeData {
        uint256 newQuorum;
    }

    // Constants
    address public constant LTS_TOKEN_ADDRESS = 0x0D2a63e9a769cAd5d881E182546c47743F400CCE;
    uint256 public constant VOTING_DELAY = 1; // 1 block
    uint256 public constant VOTING_PERIOD = 50400; // number of blocks voting lasts
    uint256 public constant TIMELOCK_DELAY = 172800; // delay after voting is successfully finished before execution is allowed

    // Events
    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        ProposalType indexed proposalType,
        string title,
        uint256 startTimestamp,
        uint256 endTimestamp
    );

    event VoteCast(uint256 indexed proposalId, address indexed voter, VoteChoice indexed choice, uint256 votingPower);

    event ProposalExecuted(uint256 indexed proposalId);

    event TokensDistributed(
        address indexed token, uint256 amount, uint256 buybackAmount, uint256 liquidityAmount, uint256 developmentAmount
    );

    event TokensWithdrawn(address indexed token, address indexed recipient, uint256 amount);

    event TimelockDelayUpdated(uint256 indexed oldTimelockDelay, uint256 indexed newTimelockDelay);

    event VotingPeriodUpdated(uint256 indexed oldVotingPeriod, uint256 indexed newVotingPeriod);

    event SendingContractUpdated(address indexed oldContract, address indexed newContract);
    event VotingPowerSignerUpdated(address indexed oldSigner, address indexed newSigner);
    event DistributionUpdated(uint8 buyback, uint8 liquidity, uint8 development);
    event QuorumUpdated(uint256 oldQuorum, uint256 newQuorum);
    event TextDataUpdated(string newTextData);
    event MinQuorumUpdated(uint256 oldMinQuorum, uint256 newMinQuorum);
    event PlatformFeesChanged(uint256 timestamp);

    // Errors
    error InvalidProposal();
    error ProposalNotActive();
    error ProposalNotSucceeded();
    error ProposalAlreadyExecuted();
    error TimelockNotMet();
    error AlreadyVoted();
    error InvalidVotingPower();
    error InvalidSignature();
    error InvalidDistribution();
    error InvalidQuorum();
    error UnauthorizedSender();
    error InsufficientBalance();
    error InvalidToken();

    IPlatformManagement public platformManagement;

    // Modifiers
    modifier onlyProtocol() {
        if (!platformManagement.isCompanyProtocol(msg.sender)) {
            revert UnauthorizedSender();
        }

        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /**
     * @dev Initialize the contract
     * @param initialOwner The initial owner of the contract
     * @param initialQuorum The initial quorum requirement
     * @param sendingContract The address of the sending contract
     * @param votingPowerSigner The address that signs voting power messages
     * @param buybackPercentage Initial percentage for buyback pool
     * @param liquidityPercentage Initial percentage for liquidity pool
     * @param developmentPercentage Initial percentage for development pool
     */
    function initialize(
        address initialOwner,
        uint256 initialQuorum,
        address sendingContract,
        address votingPowerSigner,
        uint8 buybackPercentage,
        uint8 liquidityPercentage,
        uint8 developmentPercentage
    ) public initializer {
        __Ownable_init(initialOwner);
        __ReentrancyGuard_init();
        __Pausable_init();

        platformManagement = IPlatformManagement(sendingContract);

        DAOVotingStorage storage $ = _getDAOVotingStorage();

        $.ltsToken = IERC20(LTS_TOKEN_ADDRESS);
        $.quorum = initialQuorum;
        $.sendingContract = sendingContract;
        $.votingPowerSigner = votingPowerSigner;
        $.votingPeriod = VOTING_PERIOD;
        $.timelockDelay = TIMELOCK_DELAY;

        // Validate distribution percentages
        if (buybackPercentage + liquidityPercentage + developmentPercentage > 100) {
            revert InvalidDistribution();
        }

        $.buybackPercentage = buybackPercentage;
        $.liquidityPercentage = liquidityPercentage;
        $.developmentPercentage = developmentPercentage;

        $.proposalCounter = 0;
    }

    /**
     * @dev Callback function called by the sending contract to distribute tokens
     * @param token The address of the token to distribute (address(0) for ETH)
     * @param amount The amount of tokens to distribute
     */
    function distributeTokens(address token, uint256 amount) external onlyProtocol nonReentrant {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        // Don't distribute LTS tokens
        if (token == LTS_TOKEN_ADDRESS) revert InvalidToken();

        uint256 buybackAmount = (amount * $.buybackPercentage) / 100;
        uint256 liquidityAmount = (amount * $.liquidityPercentage) / 100;
        uint256 developmentAmount = (amount * $.developmentPercentage) / 100;

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        $.buybackBalances[token] += buybackAmount;
        $.liquidityBalances[token] += liquidityAmount;
        $.developmentBalances[token] += developmentAmount;

        emit TokensDistributed(token, amount, buybackAmount, liquidityAmount, developmentAmount);
    }

    /**
     * @dev Create a new proposal
     * @param title The title of the proposal
     * @param description The description of the proposal
     * @param proposalType The type of the proposal
     * @param proposalData The encoded proposal data
     */
    function createProposal(
        string memory title,
        string memory description,
        ProposalType proposalType,
        bytes memory proposalData
    ) external returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        _validateProposalData(proposalType, proposalData);

        uint256 proposalId = ++$.proposalCounter;
        uint256 startTimestamp = block.timestamp + VOTING_DELAY;
        uint256 endTimestamp = startTimestamp + $.votingPeriod;

        $.proposals[proposalId] = Proposal({
            id: proposalId,
            title: title,
            description: description,
            proposer: msg.sender,
            proposalType: proposalType,
            startTimestamp: startTimestamp,
            endTimestamp: endTimestamp,
            timelockEnd: 0,
            forVotes: 0,
            againstVotes: 0,
            abstainVotes: 0,
            status: ProposalStatus.ACTIVE,
            proposalData: proposalData,
            executed: false
        });

        emit ProposalCreated(proposalId, msg.sender, proposalType, title, startTimestamp, endTimestamp);

        return proposalId;
    }

    /**
     * @dev Cast a vote on a proposal
     * @param proposalId The ID of the proposal
     * @param choice The voting choice (0=Against, 1=For, 2=Abstain)
     * @param votingPower The voting power of the user
     * @param signature The ECDSA signature proving voting power
     */
    function vote(uint256 proposalId, VoteChoice choice, uint256 votingPower, bytes memory signature)
        external
        whenNotPaused
    {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        Proposal storage proposal = $.proposals[proposalId];

        if (proposal.id == 0) revert InvalidProposal();
        if (block.timestamp < proposal.startTimestamp || block.timestamp > proposal.endTimestamp) {
            revert ProposalNotActive();
        }
        if ($.hasVoted[proposalId][msg.sender]) revert AlreadyVoted();

        _verifyVotingPowerSignature(msg.sender, proposalId, proposal.startTimestamp, votingPower, signature);

        $.hasVoted[proposalId][msg.sender] = true;
        $.votingPowerUsed[proposalId][msg.sender] = votingPower;

        if (choice == VoteChoice.FOR) {
            proposal.forVotes += votingPower;
        } else if (choice == VoteChoice.AGAINST) {
            proposal.againstVotes += votingPower;
        } else {
            proposal.abstainVotes += votingPower;
        }

        emit VoteCast(proposalId, msg.sender, choice, votingPower);

        if (block.timestamp > proposal.endTimestamp) {
            _updateProposalStatus(proposalId);
        }
    }

    /**
     * @dev Finalize proposal after voting period ends
     * @param proposalId The ID of the proposal to finalize
     */
    function finalizeProposal(uint256 proposalId) external {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        Proposal storage proposal = $.proposals[proposalId];
        require(block.timestamp > proposal.endTimestamp, "Voting still active");
        require(proposal.status == ProposalStatus.ACTIVE, "Already finalized");
        _updateProposalStatus(proposalId);
    }

    /**
     * @dev Execute a proposal that has succeeded and passed timelock
     * @param proposalId The ID of the proposal to execute
     */
    function executeProposal(uint256 proposalId) external nonReentrant {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        Proposal storage proposal = $.proposals[proposalId];

        if (proposal.status != ProposalStatus.SUCCEEDED && proposal.status != ProposalStatus.QUEUED) {
            revert ProposalNotSucceeded();
        }
        if (proposal.executed) revert ProposalAlreadyExecuted();

        if (proposal.status == ProposalStatus.SUCCEEDED) {
            proposal.timelockEnd = block.timestamp + TIMELOCK_DELAY;
            proposal.status = ProposalStatus.QUEUED;
            return;
        }

        if (block.timestamp < proposal.timelockEnd) revert TimelockNotMet();

        proposal.executed = true;
        proposal.status = ProposalStatus.EXECUTED;

        _executeProposalAction(proposal.proposalType, proposal.proposalData);

        emit ProposalExecuted(proposalId);
    }

    /**
     * @dev Update execution timelock delay
     * @param newTimelockDelay  - new timelock delay in seconds
     */
    function updateTimelockDelay(uint256 newTimelockDelay) external onlyOwner {
        require(newTimelockDelay > 0, "Zero timelock delay is not allowed");
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        uint256 oldTimelockDelay = $.timelockDelay;
        $.timelockDelay = newTimelockDelay;
        emit TimelockDelayUpdated(oldTimelockDelay, newTimelockDelay);
    }

    /**
     * @dev Update voting period
     * @param newVotingPeriod  - new voting period in seconds
     */
    function updateVotingPeriod(uint256 newVotingPeriod) external onlyOwner {
        require(newVotingPeriod > 0, "Zero voting period is not allowed");
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        uint256 oldVotingPeriod = $.votingPeriod;
        $.votingPeriod = newVotingPeriod;
        emit VotingPeriodUpdated(oldVotingPeriod, newVotingPeriod);
    }

    /**
     * @dev Update the sending contract address
     * @param newSendingContract The new sending contract address
     */
    function updateSendingContract(address newSendingContract) external onlyOwner {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        address oldContract = $.sendingContract;
        $.sendingContract = newSendingContract;
        platformManagement = IPlatformManagement(newSendingContract);
        emit SendingContractUpdated(oldContract, newSendingContract);
    }

    /**
     * @dev Update minimal quorum
     * @param newMinQuorum The new minimal LTS token amount for quorum
     */
    function updateMinQuorum(uint256 newMinQuorum) external onlyOwner {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        uint256 oldMinQuorum = $.minQuorum;
        $.minQuorum = newMinQuorum;
        emit MinQuorumUpdated(oldMinQuorum, oldMinQuorum);
    }

    /**
     * @dev Update the voting power signer address
     * @param newSigner The new signer address
     */
    function updateVotingPowerSigner(address newSigner) external onlyOwner {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        address oldSigner = $.votingPowerSigner;
        $.votingPowerSigner = newSigner;

        emit VotingPowerSignerUpdated(oldSigner, newSigner);
    }

    /**
     * @dev Pause the contract (only owner)
     */
    function pause() external onlyOwner {
        _pause();
    }

    /**
     * @dev Unpause the contract (only owner)
     */
    function unpause() external onlyOwner {
        _unpause();
    }

    /**
     * @dev Get proposal details
     * @param proposalId The ID of the proposal
     */
    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.proposals[proposalId];
    }

    /**
     * @dev Get proposals with pagination
     * @param offset The starting index
     * @param limit The number of proposals to return
     */
    function getProposals(uint256 offset, uint256 limit) external view returns (Proposal[] memory) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        if (offset >= $.proposalCounter) {
            return new Proposal[](0);
        }

        uint256 end = offset + limit;
        if (end > $.proposalCounter) {
            end = $.proposalCounter;
        }

        Proposal[] memory proposals = new Proposal[](end - offset);
        for (uint256 i = offset; i < end; i++) {
            proposals[i - offset] = $.proposals[i + 1];
        }

        return proposals;
    }

    /**
     * @dev Get LTS token balance held by contract
     */
    function getLTSBalance() public view returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.ltsToken.balanceOf(address(this));
    }

    /**
     * @dev Get current proposal count
     */
    function getProposalCount() external view returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.proposalCounter;
    }

    /**
     * @dev Get pool balances for a token
     * @param token The token address (address(0) for ETH)
     */
    function getPoolBalances(address token)
        external
        view
        returns (uint256 buyback, uint256 liquidity, uint256 development)
    {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return ($.buybackBalances[token], $.liquidityBalances[token], $.developmentBalances[token]);
    }

    /**
     * @dev Get distribution percentages
     */
    function getDistributionPercentages() external view returns (uint8 buyback, uint8 liquidity, uint8 development) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return ($.buybackPercentage, $.liquidityPercentage, $.developmentPercentage);
    }

    /**
     * @dev Get current quorum
     */
    function getQuorum() external view returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.quorum;
    }

    /**
     * @dev Get current minimal allowed quorum
     */
    function getMinQuorum() external view returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.minQuorum;
    }

    /**
     * @dev Get stored text data
     */
    function getTextData() external view returns (string memory) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.textData;
    }

    /**
     * @dev Get sending contract address
     */
    function getSendingContract() external view returns (address) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.sendingContract;
    }

    /**
     * @dev Get voting power signer address
     */
    function getVotingPowerSigner() external view returns (address) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.votingPowerSigner;
    }

    /**
     * @dev Check if user has voted on a proposal
     * @param proposalId The proposal ID
     * @param user The user address
     */
    function hasUserVoted(uint256 proposalId, address user) external view returns (bool) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.hasVoted[proposalId][user];
    }

    /**
     * @dev Get user's nonce for signature verification
     * @param user The user address
     */
    function getNonce(address user) external view returns (uint256) {
        DAOVotingStorage storage $ = _getDAOVotingStorage();
        return $.nonces[user];
    }

    /**
     * @dev Validate proposal data based on type
     */
    function _validateProposalData(ProposalType proposalType, bytes memory proposalData) internal view {
        if (proposalType == ProposalType.TOKEN_TRANSFER) {
            TokenTransferData memory data = abi.decode(proposalData, (TokenTransferData));
            if (data.recipient == address(0) || data.amount == 0) {
                revert InvalidProposal();
            }
            // Pool validation not required for LTS token (uses contract balance directly)
            if (data.token != LTS_TOKEN_ADDRESS && uint8(data.fromPool) > 2) {
                revert InvalidProposal();
            }
        } else if (proposalType == ProposalType.DISTRIBUTION_CHANGE) {
            DistributionChangeData memory data = abi.decode(proposalData, (DistributionChangeData));
            if (data.newBuybackPercentage + data.newLiquidityPercentage + data.newDevelopmentPercentage > 100) {
                revert InvalidDistribution();
            }
        } else if (proposalType == ProposalType.QUORUM_CHANGE) {
            QuorumChangeData memory data = abi.decode(proposalData, (QuorumChangeData));
            DAOVotingStorage storage $ = _getDAOVotingStorage();
            uint256 totalSupply = $.ltsToken.totalSupply();
            uint256 ltsBalance = getLTSBalance();
            if (data.newQuorum < $.minQuorum || data.newQuorum > totalSupply - ltsBalance) revert InvalidQuorum();
        } else if (proposalType == ProposalType.FEES_CHANGE) {
            SetPlatformFeeByTypeOptions memory data = abi.decode(proposalData, (SetPlatformFeeByTypeOptions));
            for (uint256 i = 0; i < data.platformFeePercentsByTypes.length; i++) {
                PlatformFeePercentDetails memory detail = data.platformFeePercentsByTypes[i];
                if (uint8(detail.feeType) > uint8(PlatformFeeType.AUTOMATION)) {
                    revert InvalidDistribution();
                }
                if (detail.percent > 100) revert InvalidDistribution();
            }

            for (uint256 i = 0; i < data.referralSystemRoyaltiesPercentsByTypes.length; i++) {
                PlatformFeePercentDetails memory detail = data.referralSystemRoyaltiesPercentsByTypes[i];
                if (uint8(detail.feeType) > uint8(PlatformFeeType.AUTOMATION)) {
                    revert InvalidDistribution();
                }
                if (detail.percent > 100) revert InvalidDistribution();
            }
        }
    }

    /**
     * @dev Verify voting power signature
     */
    function _verifyVotingPowerSignature(
        address voter,
        uint256 proposalId,
        uint256 blockNumber,
        uint256 votingPower,
        bytes memory signature
    ) internal {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        uint256 nonce = $.nonces[voter];
        $.nonces[voter]++;

        bytes32 messageHash = keccak256(abi.encodePacked(voter, proposalId, blockNumber, votingPower, nonce));

        // Create Ethereum Signed Message hash manually
        bytes32 ethSignedMessageHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));

        address recoveredSigner = ethSignedMessageHash.recover(signature);

        if (recoveredSigner != $.votingPowerSigner) revert InvalidSignature();
        if (votingPower == 0) revert InvalidVotingPower();
    }

    /**
     * @dev Update proposal status based on voting results
     */
    function _updateProposalStatus(uint256 proposalId) internal {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        Proposal storage proposal = $.proposals[proposalId];
        uint256 totalVotes = proposal.forVotes + proposal.againstVotes + proposal.abstainVotes;

        if (totalVotes >= $.quorum && proposal.forVotes > proposal.againstVotes) {
            proposal.status = ProposalStatus.SUCCEEDED;
        } else {
            proposal.status = ProposalStatus.DEFEATED;
        }
    }

    /**
     * @dev Execute proposal action based on type
     */
    function _executeProposalAction(ProposalType proposalType, bytes memory proposalData) internal {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        if (proposalType == ProposalType.TOKEN_TRANSFER) {
            TokenTransferData memory data = abi.decode(proposalData, (TokenTransferData));
            _executeTokenTransfer(data);
        } else if (proposalType == ProposalType.DISTRIBUTION_CHANGE) {
            DistributionChangeData memory data = abi.decode(proposalData, (DistributionChangeData));
            _executeDistributionChange(data);
        } else if (proposalType == ProposalType.TEXT_DATA_CHANGE) {
            TextDataChangeData memory data = abi.decode(proposalData, (TextDataChangeData));
            $.textData = data.newTextData;
            emit TextDataUpdated(data.newTextData);
        } else if (proposalType == ProposalType.QUORUM_CHANGE) {
            QuorumChangeData memory data = abi.decode(proposalData, (QuorumChangeData));
            uint256 oldQuorum = $.quorum;
            $.quorum = data.newQuorum;
            emit QuorumUpdated(oldQuorum, data.newQuorum);
        } else if (proposalType == ProposalType.FEES_CHANGE) {
            SetPlatformFeeByTypeOptions memory options = abi.decode(proposalData, (SetPlatformFeeByTypeOptions));
            IPlatformManagement($.sendingContract).setPlatformFeesByTypes(options);
            emit PlatformFeesChanged(block.timestamp);
        }
    }

    /**
     * @dev Execute token transfer from specific pool or contract balance (for LTS)
     */
    function _executeTokenTransfer(TokenTransferData memory data) internal {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        if (data.token == LTS_TOKEN_ADDRESS) {
            uint256 contractLTSBalance = $.ltsToken.balanceOf(address(this));
            if (contractLTSBalance < data.amount) revert InsufficientBalance();

            $.ltsToken.safeTransfer(data.recipient, data.amount);
            emit TokensWithdrawn(data.token, data.recipient, data.amount);
            return;
        }

        uint256 poolBalance;

        if (data.fromPool == PoolType.BUYBACK) {
            poolBalance = $.buybackBalances[data.token];
        } else if (data.fromPool == PoolType.LIQUIDITY) {
            poolBalance = $.liquidityBalances[data.token];
        } else if (data.fromPool == PoolType.DEVELOPMENT) {
            poolBalance = $.developmentBalances[data.token];
        }

        if (poolBalance < data.amount) revert InsufficientBalance();

        if (data.fromPool == PoolType.BUYBACK) {
            $.buybackBalances[data.token] -= data.amount;
        } else if (data.fromPool == PoolType.LIQUIDITY) {
            $.liquidityBalances[data.token] -= data.amount;
        } else if (data.fromPool == PoolType.DEVELOPMENT) {
            $.developmentBalances[data.token] -= data.amount;
        }
        IERC20(data.token).safeTransfer(data.recipient, data.amount);
        emit TokensWithdrawn(data.token, data.recipient, data.amount);
    }

    /**
     * @dev Execute distribution change
     */
    function _executeDistributionChange(DistributionChangeData memory data) internal {
        DAOVotingStorage storage $ = _getDAOVotingStorage();

        $.buybackPercentage = data.newBuybackPercentage;
        $.liquidityPercentage = data.newLiquidityPercentage;
        $.developmentPercentage = data.newDevelopmentPercentage;

        emit DistributionUpdated(data.newBuybackPercentage, data.newLiquidityPercentage, data.newDevelopmentPercentage);
    }

    uint256[50] private __gap;
}
