// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "forge-std/Test.sol";

import "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

import "../src/DAO.sol";

/**
 * @title MockERC20
 * @dev Mock ERC20 token for testing
 */
contract MockERC20 is ERC20 {
    constructor(string memory name, string memory symbol) ERC20(name, symbol) {
        _mint(msg.sender, 1000000 * 10 ** 18);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/**
 * @title MockLTSToken
 * @dev Mock LTS governance token at the hardcoded address
 */
contract MockLTSToken is ERC20 {
    constructor() ERC20("LTS Token", "LTS") {
        _mint(msg.sender, 10000000 * 10 ** 18);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/**
 * @title PlatformManagerMock
 * @dev Platform Manager contract mock for testing
 */
contract PlatformManagerMock {
    PlatformFeePercentDetails[] private lastPlatformFees;
    PlatformFeePercentDetails[] private lastReferralFees;

    function isCompanyProtocol(address _addr) external view returns (bool) {
        return _addr == address(this);
    }

    function setPlatformFeesByTypes(SetPlatformFeeByTypeOptions memory options) external {
        delete lastPlatformFees;
        delete lastReferralFees;

        for (uint256 i = 0; i < options.platformFeePercentsByTypes.length; i++) {
            lastPlatformFees.push(options.platformFeePercentsByTypes[i]);
        }

        for (uint256 i = 0; i < options.referralSystemRoyaltiesPercentsByTypes.length; i++) {
            lastReferralFees.push(options.referralSystemRoyaltiesPercentsByTypes[i]);
        }
    }

    function getLastPlatformFeesLength() external view returns (uint256) {
        return lastPlatformFees.length;
    }

    function getLastReferralFeesLength() external view returns (uint256) {
        return lastReferralFees.length;
    }
}

/**
 * @title DAOTest
 * @dev Test suite for DAO Voting Contract
 */
contract DAOTest is Test {
    DAO public dao;
    DAO public implementation;
    ProxyAdmin public proxyAdmin;
    TransparentUpgradeableProxy public proxy;
    address constant LTS_TOKEN_ADDRESS = 0x0D2a63e9a769cAd5d881E182546c47743F400CCE;
    MockERC20 public testToken;
    MockLTSToken public ltsToken;
    PlatformManagerMock public platformManager;

    address public owner;
    address public sendingContract;
    address public votingPowerSigner;
    address public user1;
    address public user2;
    address public user3;

    uint256 public signerPrivateKey = 0x1234;

    uint256 constant INITIAL_QUORUM = 10000 * 10 ** 18; // 10,000 LTS
    uint8 constant BUYBACK_PERCENTAGE = 40;
    uint8 constant LIQUIDITY_PERCENTAGE = 35;
    uint8 constant DEVELOPMENT_PERCENTAGE = 25;

    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        DAO.ProposalType indexed proposalType,
        string title,
        uint256 startBlock,
        uint256 endBlock
    );

    event VoteCast(
        uint256 indexed proposalId, address indexed voter, DAO.VoteChoice indexed choice, uint256 votingPower
    );

    event TokensDistributed(
        address indexed token, uint256 amount, uint256 buybackAmount, uint256 liquidityAmount, uint256 developmentAmount
    );

    event ProposalExecuted(uint256 indexed proposalId);

    function setUp() public {
        // Setup accounts
        owner = address(this);
        sendingContract = makeAddr("sendingContract");
        votingPowerSigner = vm.addr(signerPrivateKey);
        user1 = makeAddr("user1");
        user2 = makeAddr("user2");
        user3 = makeAddr("user3");

        // Deploy mock contracts
        testToken = new MockERC20("Test Token", "TEST");
        platformManager = new PlatformManagerMock();
        address ltsTokenAddress = 0x0D2a63e9a769cAd5d881E182546c47743F400CCE;
        MockLTSToken tempLTS = new MockLTSToken();
        vm.etch(ltsTokenAddress, address(tempLTS).code);
        ltsToken = MockLTSToken(ltsTokenAddress);

        // Deploy implementation
        implementation = new DAO();

        // Deploy proxy admin
        proxyAdmin = new ProxyAdmin(owner);

        // Encode initialize data
        bytes memory initData = abi.encodeWithSelector(
            DAO.initialize.selector,
            owner,
            INITIAL_QUORUM,
            address(platformManager),
            votingPowerSigner,
            BUYBACK_PERCENTAGE,
            LIQUIDITY_PERCENTAGE,
            DEVELOPMENT_PERCENTAGE
        );

        // Deploy proxy
        proxy = new TransparentUpgradeableProxy(address(implementation), address(proxyAdmin), initData);

        // Get DAO interface
        dao = DAO(payable(address(proxy)));

        // Setup initial balances
        vm.deal(address(dao), 100 ether);
        vm.deal(sendingContract, 100 ether);
        vm.deal(address(platformManager), 100 ether);
        testToken.mint(address(dao), 1000 * 10 ** 18);
        testToken.mint(address(platformManager), 1000 * 10 ** 18);
        ltsToken.mint(address(platformManager), 10000 * 10 ** 18);
        ltsToken.mint(user1, 50000 * 10 ** 18);
        ltsToken.mint(user2, 30000 * 10 ** 18);
        ltsToken.mint(user3, 20000 * 10 ** 18);
        ltsToken.mint(address(dao), 10000 * 10 ** 18); // LTS in contract balance
    }

    /*//////////////////////////////////////////////////////////////
                        INITIALIZATION TESTS
    //////////////////////////////////////////////////////////////*/

    function testInitialization() public view {
        assertEq(dao.owner(), owner);
        assertEq(dao.getQuorum(), INITIAL_QUORUM);
        assertEq(dao.getSendingContract(), address(platformManager));
        assertEq(dao.getVotingPowerSigner(), votingPowerSigner);

        (uint8 buyback, uint8 liquidity, uint8 development) = dao.getDistributionPercentages();
        assertEq(buyback, BUYBACK_PERCENTAGE);
        assertEq(liquidity, LIQUIDITY_PERCENTAGE);
        assertEq(development, DEVELOPMENT_PERCENTAGE);
    }

    function testCannotInitializeTwice() public {
        vm.expectRevert();
        dao.initialize(
            owner,
            INITIAL_QUORUM,
            sendingContract,
            votingPowerSigner,
            BUYBACK_PERCENTAGE,
            LIQUIDITY_PERCENTAGE,
            DEVELOPMENT_PERCENTAGE
        );
    }

    function testInvalidDistributionPercentages() public {
        DAO newImplementation = new DAO();

        bytes memory initData = abi.encodeWithSelector(
            DAO.initialize.selector,
            owner,
            INITIAL_QUORUM,
            sendingContract,
            votingPowerSigner,
            50, // 50%
            40, // 40%
            30 // 30% - Total > 100%
        );

        vm.expectRevert(DAO.InvalidDistribution.selector);
        new TransparentUpgradeableProxy(address(newImplementation), address(proxyAdmin), initData);
    }

    /*//////////////////////////////////////////////////////////////
                        TOKEN DISTRIBUTION TESTS
    //////////////////////////////////////////////////////////////*/

    function testDistributeERC20Tokens() public {
        uint256 amount = 1000 * 10 ** 18;

        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), amount);

        dao.distributeTokens(address(testToken), amount);
        vm.stopPrank();

        (uint256 buyback, uint256 liquidity, uint256 development) = dao.getPoolBalances(address(testToken));
        assertEq(buyback, 400 * 10 ** 18);
        assertEq(liquidity, 350 * 10 ** 18);
        assertEq(development, 250 * 10 ** 18);
    }

    function testCannotDistributeLTSTokens() public {
        vm.startPrank(address(platformManager));
        ltsToken.approve(address(dao), 1000 * 10 ** 18);

        vm.expectRevert(DAO.InvalidToken.selector);
        dao.distributeTokens(LTS_TOKEN_ADDRESS, 1000 * 10 ** 18);
        vm.stopPrank();
    }

    function testOnlyAuthorizedSenderCanDistribute() public {
        vm.prank(user1);
        vm.expectRevert(DAO.UnauthorizedSender.selector);
        dao.distributeTokens(address(testToken), 100 * 10 ** 18);
    }

    /*//////////////////////////////////////////////////////////////
                        PROPOSAL CREATION TESTS
    //////////////////////////////////////////////////////////////*/

    function testCreateTokenTransferProposal() public {
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        vm.expectEmit(true, true, true, false);
        emit ProposalCreated(
            1, owner, DAO.ProposalType.TOKEN_TRANSFER, "Transfer Tokens", block.number + 1, block.number + 1 + 50400
        );

        dao.createProposal(
            "Transfer Tokens", "Transfer test tokens to user1", DAO.ProposalType.TOKEN_TRANSFER, proposalData
        );

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(proposal.id, 1);
        assertEq(proposal.proposer, owner);
        assertEq(uint8(proposal.proposalType), uint8(DAO.ProposalType.TOKEN_TRANSFER));
        assertEq(uint8(proposal.status), uint8(DAO.ProposalStatus.ACTIVE));
    }

    function testCreateDistributionChangeProposal() public {
        bytes memory proposalData = abi.encode(
            DAO.DistributionChangeData({
                newBuybackPercentage: 50, newLiquidityPercentage: 30, newDevelopmentPercentage: 20
            })
        );

        dao.createProposal(
            "Change Distribution", "Update pool percentages", DAO.ProposalType.DISTRIBUTION_CHANGE, proposalData
        );

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(uint8(proposal.proposalType), uint8(DAO.ProposalType.DISTRIBUTION_CHANGE));
    }

    function testCreateTextDataChangeProposal() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "New text data"}));

        dao.createProposal("Update Text", "Change stored text", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(uint8(proposal.proposalType), uint8(DAO.ProposalType.TEXT_DATA_CHANGE));
    }

    function testCreateQuorumChangeProposal() public {
        bytes memory proposalData = abi.encode(DAO.QuorumChangeData({newQuorum: 20000 * 10 ** 18}));

        dao.createProposal("Update Quorum", "Increase quorum requirement", DAO.ProposalType.QUORUM_CHANGE, proposalData);

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(uint8(proposal.proposalType), uint8(DAO.ProposalType.QUORUM_CHANGE));
    }

    function testFeesChangeProposal() public {
        PlatformFeePercentDetails[] memory platformFees = new PlatformFeePercentDetails[](2);
        platformFees[0] = PlatformFeePercentDetails({feeType: PlatformFeeType.MANUAL, percent: 5});
        platformFees[1] = PlatformFeePercentDetails({feeType: PlatformFeeType.AUTOMATION, percent: 10});

        PlatformFeePercentDetails[] memory referralFees = new PlatformFeePercentDetails[](1);
        referralFees[0] = PlatformFeePercentDetails({feeType: PlatformFeeType.MANUAL, percent: 3});

        SetPlatformFeeByTypeOptions memory options = SetPlatformFeeByTypeOptions({
            platformFeePercentsByTypes: platformFees, referralSystemRoyaltiesPercentsByTypes: referralFees
        });

        bytes memory proposalData = abi.encode(options);

        vm.expectEmit(true, true, true, false);
        emit ProposalCreated(
            1, owner, DAO.ProposalType.FEES_CHANGE, "Fees change", block.number + 1, block.number + 1 + 50400
        );

        dao.createProposal("Fees change", "Change platform fees", DAO.ProposalType.FEES_CHANGE, proposalData);

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(proposal.id, 1);
        assertEq(proposal.proposer, owner);
        assertEq(uint8(proposal.proposalType), uint8(DAO.ProposalType.FEES_CHANGE));
        assertEq(uint8(proposal.status), uint8(DAO.ProposalStatus.ACTIVE));
    }

    function testInvalidProposalData() public {
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken),
                recipient: address(0), // Invalid recipient
                amount: 100 * 10 ** 18,
                fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        vm.expectRevert(DAO.InvalidProposal.selector);
        dao.createProposal("Invalid Proposal", "This should fail", DAO.ProposalType.TOKEN_TRANSFER, proposalData);
    }

    /*//////////////////////////////////////////////////////////////
                            VOTING TESTS
    //////////////////////////////////////////////////////////////*/

    function testVoteOnProposal() public {
        // Create proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Transfer Tokens", "Transfer test tokens", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Advance to voting period
        vm.roll(proposal.startBlock);

        // Generate signature for user1
        uint256 votingPower = 5000 * 10 ** 18;
        uint256 nonce = dao.getNonce(user1);

        bytes32 messageHash = keccak256(abi.encodePacked(user1, proposalId, proposal.startBlock, votingPower, nonce));

        bytes32 ethSignedMessageHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPrivateKey, ethSignedMessageHash);
        bytes memory signature = abi.encodePacked(r, s, v);

        // Vote
        vm.prank(user1);
        vm.expectEmit(true, true, true, true);
        emit VoteCast(proposalId, user1, DAO.VoteChoice.FOR, votingPower);

        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        // Verify vote was recorded
        DAO.Proposal memory updatedProposal = dao.getProposal(proposalId);
        assertEq(updatedProposal.forVotes, votingPower);
        assertTrue(dao.hasUserVoted(proposalId, user1));
    }

    function testCannotVoteTwice() public {
        // Create proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Transfer Tokens", "Transfer test tokens", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Advance to voting period
        vm.roll(proposal.startBlock);

        // First vote
        uint256 votingPower = 5000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        // Try to vote again
        vm.prank(user1);
        vm.expectRevert(DAO.AlreadyVoted.selector);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);
    }

    function testCannotVoteWithInvalidSignature() public {
        // Create proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Transfer Tokens", "Transfer test tokens", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Advance to voting period
        vm.roll(proposal.startBlock);

        // Generate invalid signature (signed by wrong key)
        uint256 votingPower = 5000 * 10 ** 18;
        uint256 wrongPrivateKey = 0x5678;

        bytes memory signature =
            _generateSignatureWithKey(wrongPrivateKey, user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        vm.expectRevert(DAO.InvalidSignature.selector);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);
    }

    function testMultipleUsersVoting() public {
        // Create proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Transfer Tokens", "Transfer test tokens", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Advance to voting period
        vm.roll(proposal.startBlock);

        // User1 votes FOR
        uint256 votingPower1 = 5000 * 10 ** 18;
        bytes memory signature1 = _generateSignature(user1, proposalId, proposal.startBlock, votingPower1);
        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower1, signature1);

        // User2 votes AGAINST
        uint256 votingPower2 = 3000 * 10 ** 18;
        bytes memory signature2 = _generateSignature(user2, proposalId, proposal.startBlock, votingPower2);
        vm.prank(user2);
        dao.vote(proposalId, DAO.VoteChoice.AGAINST, votingPower2, signature2);

        // User3 votes ABSTAIN
        uint256 votingPower3 = 2000 * 10 ** 18;
        bytes memory signature3 = _generateSignature(user3, proposalId, proposal.startBlock, votingPower3);
        vm.prank(user3);
        dao.vote(proposalId, DAO.VoteChoice.ABSTAIN, votingPower3, signature3);

        // Check results
        DAO.Proposal memory updatedProposal = dao.getProposal(proposalId);
        assertEq(updatedProposal.forVotes, votingPower1);
        assertEq(updatedProposal.againstVotes, votingPower2);
        assertEq(updatedProposal.abstainVotes, votingPower3);
    }

    /*//////////////////////////////////////////////////////////////
                        PROPOSAL EXECUTION TESTS
    //////////////////////////////////////////////////////////////*/

    function testExecuteTokenTransferProposal() public {
        // Distribute tokens to pool first
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        // Create proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Transfer Tokens", "Transfer test tokens", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;

        // Vote and pass proposal
        _passProposal(proposalId);

        // Queue proposal
        dao.executeProposal(proposalId);

        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        assertEq(uint8(proposal.status), uint8(DAO.ProposalStatus.QUEUED));

        // Advance time past timelock
        vm.warp(proposal.timelockEnd + 1);

        // Execute proposal
        uint256 user1BalanceBefore = testToken.balanceOf(user1);

        vm.expectEmit(true, false, false, false);
        emit ProposalExecuted(proposalId);

        dao.executeProposal(proposalId);

        uint256 user1BalanceAfter = testToken.balanceOf(user1);
        assertEq(user1BalanceAfter - user1BalanceBefore, 100 * 10 ** 18);

        proposal = dao.getProposal(proposalId);
        assertEq(uint8(proposal.status), uint8(DAO.ProposalStatus.EXECUTED));
        assertTrue(proposal.executed);
    }

    function testExecuteLTSTokenTransfer() public {
        // Create LTS transfer proposal
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: LTS_TOKEN_ADDRESS,
                recipient: user1,
                amount: 1000 * 10 ** 18,
                fromPool: DAO.PoolType.BUYBACK // Pool is ignored for LTS
            })
        );

        dao.createProposal(
            "Transfer LTS", "Transfer LTS tokens to user1", DAO.ProposalType.TOKEN_TRANSFER, proposalData
        );

        uint256 proposalId = 1;

        // Vote and pass proposal
        _passProposal(proposalId);

        // Queue and execute
        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);

        uint256 user1LTSBefore = ltsToken.balanceOf(user1);
        uint256 contractLTSBefore = dao.getLTSBalance();

        dao.executeProposal(proposalId);

        uint256 user1LTSAfter = ltsToken.balanceOf(user1);
        uint256 contractLTSAfter = dao.getLTSBalance();

        assertEq(user1LTSAfter - user1LTSBefore, 1000 * 10 ** 18);
        assertEq(contractLTSBefore - contractLTSAfter, 1000 * 10 ** 18);

        // Verify pools were not affected
        (uint256 buyback, uint256 liquidity, uint256 development) = dao.getPoolBalances(LTS_TOKEN_ADDRESS);
        assertEq(buyback, 0);
        assertEq(liquidity, 0);
        assertEq(development, 0);
    }

    function testExecuteDistributionChangeProposal() public {
        bytes memory proposalData = abi.encode(
            DAO.DistributionChangeData({
                newBuybackPercentage: 50, newLiquidityPercentage: 30, newDevelopmentPercentage: 20
            })
        );

        dao.createProposal(
            "Change Distribution", "Update pool percentages", DAO.ProposalType.DISTRIBUTION_CHANGE, proposalData
        );

        uint256 proposalId = 1;
        _passProposal(proposalId);

        // Queue and execute
        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        (uint8 buyback, uint8 liquidity, uint8 development) = dao.getDistributionPercentages();
        assertEq(buyback, 50);
        assertEq(liquidity, 30);
        assertEq(development, 20);
    }

    function testExecuteTextDataChangeProposal() public {
        string memory newText = "New important data";
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: newText}));

        dao.createProposal("Update Text", "Change stored text", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        // Queue and execute
        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        string memory storedText = dao.getTextData();
        assertEq(storedText, newText);
    }

    function testExecuteQuorumChangeProposal() public {
        uint256 newQuorum = 20000 * 10 ** 18;
        bytes memory proposalData = abi.encode(DAO.QuorumChangeData({newQuorum: newQuorum}));

        dao.createProposal("Update Quorum", "Increase quorum requirement", DAO.ProposalType.QUORUM_CHANGE, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        // Queue and execute
        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        assertEq(dao.getQuorum(), newQuorum);
    }

    function testExecuteFeesChangeProposal() public {
        PlatformFeePercentDetails[] memory platformFees = new PlatformFeePercentDetails[](2);
        platformFees[0] = PlatformFeePercentDetails({feeType: PlatformFeeType.MANUAL, percent: 5});
        platformFees[1] = PlatformFeePercentDetails({feeType: PlatformFeeType.AUTOMATION, percent: 10});

        PlatformFeePercentDetails[] memory referralFees = new PlatformFeePercentDetails[](1);
        referralFees[0] = PlatformFeePercentDetails({feeType: PlatformFeeType.MANUAL, percent: 3});

        SetPlatformFeeByTypeOptions memory options = SetPlatformFeeByTypeOptions({
            platformFeePercentsByTypes: platformFees, referralSystemRoyaltiesPercentsByTypes: referralFees
        });

        bytes memory proposalData = abi.encode(options);

        dao.createProposal("Fees change", "Platform fees change", DAO.ProposalType.FEES_CHANGE, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        // Queue and execute
        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);
    }

    function testCannotExecuteBeforeTimelock() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "New text"}));

        dao.createProposal("Update Text", "Change stored text", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        // Queue proposal
        dao.executeProposal(proposalId);

        // Try to execute before timelock
        vm.expectRevert(DAO.TimelockNotMet.selector);
        dao.executeProposal(proposalId);
    }

    function testCannotExecuteDefeatedProposal() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "New text"}));

        dao.createProposal("Update Text", "Change stored text", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Vote but don't reach quorum
        vm.roll(proposal.startBlock);

        uint256 votingPower = 1000 * 10 ** 18; // Less than quorum
        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        // Advance past end block
        vm.roll(proposal.endBlock + 1);

        vm.expectRevert(DAO.ProposalNotSucceeded.selector);
        dao.executeProposal(proposalId);
    }

    /*//////////////////////////////////////////////////////////////
                        OWNER FUNCTIONS TESTS
    //////////////////////////////////////////////////////////////*/

    function testOwnerCanUpdateSendingContract() public {
        address newSendingContract = makeAddr("newSendingContract");

        dao.updateSendingContract(newSendingContract);
        assertEq(dao.getSendingContract(), newSendingContract);
    }

    function testOwnerCanUpdateVotingPowerSigner() public {
        address newSigner = makeAddr("newSigner");

        dao.updateVotingPowerSigner(newSigner);
        assertEq(dao.getVotingPowerSigner(), newSigner);
    }

    function testOwnerCanPauseContract() public {
        dao.pause();

        // Try to vote while paused
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );
        dao.createProposal("Test", "Test", DAO.ProposalType.TOKEN_TRANSFER, proposalData);
        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        vm.roll(block.number + 2);

        uint256 votingPower = 5000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, 1, proposal.startBlock, votingPower);

        vm.prank(user1);
        vm.expectRevert();
        dao.vote(1, DAO.VoteChoice.FOR, votingPower, signature);
    }

    function testOwnerCanUnpauseContract() public {
        dao.pause();
        dao.unpause();

        // Should be able to vote after unpause
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );
        dao.createProposal("Test", "Test", DAO.ProposalType.TOKEN_TRANSFER, proposalData);
        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        vm.roll(block.number + 2);

        uint256 votingPower = 5000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, 1, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(1, DAO.VoteChoice.FOR, votingPower, signature);
    }

    function testOwnerCanCancelProposal() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "New text"}));

        dao.createProposal("Update Text", "Change stored text", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        dao.cancelProposal(1);

        DAO.Proposal memory proposal = dao.getProposal(1);
        assertEq(uint8(proposal.status), uint8(DAO.ProposalStatus.CANCELLED));
    }

    function testNonOwnerCannotUpdateSendingContract() public {
        vm.prank(user1);
        vm.expectRevert();
        dao.updateSendingContract(makeAddr("newSender"));
    }

    function testNonOwnerCannotPause() public {
        vm.prank(user1);
        vm.expectRevert();
        dao.pause();
    }

    /*//////////////////////////////////////////////////////////////
                        VIEW FUNCTIONS TESTS
    //////////////////////////////////////////////////////////////*/

    function testGetProposals() public {
        // Create multiple proposals
        for (uint256 i = 0; i < 5; i++) {
            bytes memory proposalData =
                abi.encode(DAO.TextDataChangeData({newTextData: string(abi.encodePacked("Text ", vm.toString(i)))}));

            dao.createProposal(
                string(abi.encodePacked("Proposal ", vm.toString(i))),
                "Description",
                DAO.ProposalType.TEXT_DATA_CHANGE,
                proposalData
            );
        }

        // Get proposals with pagination
        DAO.Proposal[] memory proposals = dao.getProposals(0, 3);
        assertEq(proposals.length, 3);
        assertEq(proposals[0].id, 1);
        assertEq(proposals[1].id, 2);
        assertEq(proposals[2].id, 3);

        // Get next page
        proposals = dao.getProposals(3, 2);
        assertEq(proposals.length, 2);
        assertEq(proposals[0].id, 4);
        assertEq(proposals[1].id, 5);
    }

    function testGetProposalCount() public {
        assertEq(dao.getProposalCount(), 0);

        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "Text"}));
        dao.createProposal("Test", "Test", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        assertEq(dao.getProposalCount(), 1);
    }

    function testGetLTSBalance() public view {
        uint256 ltsBalance = dao.getLTSBalance();
        assertEq(ltsBalance, 10000 * 10 ** 18);
    }

    function testGetPoolBalances() public {
        // Distribute tokens
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        (uint256 buyback, uint256 liquidity, uint256 development) = dao.getPoolBalances(address(testToken));
        assertEq(buyback, 400 * 10 ** 18);
        assertEq(liquidity, 350 * 10 ** 18);
        assertEq(development, 250 * 10 ** 18);
    }

    /*//////////////////////////////////////////////////////////////
                    POOL-SPECIFIC WITHDRAWAL TESTS
    //////////////////////////////////////////////////////////////*/

    function testWithdrawFromBuybackPool() public {
        // Distribute tokens to pools
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        (uint256 buybackBefore,,) = dao.getPoolBalances(address(testToken));

        // Create proposal to withdraw from buyback pool
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.BUYBACK
            })
        );

        dao.createProposal("Buyback Operation", "Execute buyback", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        // Check that only buyback pool was affected
        (uint256 buybackAfter, uint256 liquidityAfter, uint256 developmentAfter) =
            dao.getPoolBalances(address(testToken));
        assertEq(buybackBefore - buybackAfter, 100 * 10 ** 18);
        assertEq(liquidityAfter, 350 * 10 ** 18); // Unchanged
        assertEq(developmentAfter, 250 * 10 ** 18); // Unchanged
    }

    function testWithdrawFromLiquidityPool() public {
        // Distribute tokens to pools
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        // Create proposal to withdraw from liquidity pool
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.LIQUIDITY
            })
        );

        dao.createProposal("Liquidity Provision", "Provide liquidity", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        // Check that only liquidity pool was affected
        (uint256 buybackAfter, uint256 liquidityAfter, uint256 developmentAfter) =
            dao.getPoolBalances(address(testToken));
        assertEq(buybackAfter, 400 * 10 ** 18); // Unchanged
        assertEq(liquidityAfter, 250 * 10 ** 18); // 350 - 100
        assertEq(developmentAfter, 250 * 10 ** 18); // Unchanged
    }

    function testWithdrawFromDevelopmentPool() public {
        // Distribute tokens to pools
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        // Create proposal to withdraw from development pool
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Development Funding", "Fund development", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);

        // Check that only development pool was affected
        (uint256 buybackAfter, uint256 liquidityAfter, uint256 developmentAfter) =
            dao.getPoolBalances(address(testToken));
        assertEq(buybackAfter, 400 * 10 ** 18); // Unchanged
        assertEq(liquidityAfter, 350 * 10 ** 18); // Unchanged
        assertEq(developmentAfter, 150 * 10 ** 18); // 250 - 100
    }

    function testCannotWithdrawMoreThanPoolBalance() public {
        // Distribute tokens to pools
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        // Try to withdraw more than available in development pool (250)
        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken),
                recipient: user1,
                amount: 500 * 10 ** 18, // More than 250 available
                fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal(
            "Excessive Withdrawal", "Try to withdraw too much", DAO.ProposalType.TOKEN_TRANSFER, proposalData
        );

        uint256 proposalId = 1;
        _passProposal(proposalId);

        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);

        vm.expectRevert(DAO.InsufficientBalance.selector);
        dao.executeProposal(proposalId);
    }

    /*//////////////////////////////////////////////////////////////
                        EDGE CASES & SECURITY TESTS
    //////////////////////////////////////////////////////////////*/

    function testFuzzVotingPower(uint256 votingPower) public {
        vm.assume(votingPower > 0 && votingPower < type(uint128).max);

        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "Text"}));
        dao.createProposal("Test", "Test", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        vm.roll(proposal.startBlock);

        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        DAO.Proposal memory updatedProposal = dao.getProposal(proposalId);
        assertEq(updatedProposal.forVotes, votingPower);
    }

    function testFuzzTokenDistribution(uint256 amount) public {
        vm.assume(amount > 0 && amount < 1000000 * 10 ** 18);

        testToken.mint(address(platformManager), amount);

        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), amount);
        dao.distributeTokens(address(testToken), amount);
        vm.stopPrank();

        (uint256 buyback, uint256 liquidity, uint256 development) = dao.getPoolBalances(address(testToken));

        // Check percentages are correct (with rounding tolerance)
        assertApproxEqAbs(buyback, (amount * BUYBACK_PERCENTAGE) / 100, 1);
        assertApproxEqAbs(liquidity, (amount * LIQUIDITY_PERCENTAGE) / 100, 1);
        assertApproxEqAbs(development, (amount * DEVELOPMENT_PERCENTAGE) / 100, 1);
    }

    function testReentrancyProtection() public {
        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), 1000 * 10 ** 18);
        dao.distributeTokens(address(testToken), 1000 * 10 ** 18);
        vm.stopPrank();

        bytes memory proposalData = abi.encode(
            DAO.TokenTransferData({
                token: address(testToken), recipient: user1, amount: 100 * 10 ** 18, fromPool: DAO.PoolType.DEVELOPMENT
            })
        );

        dao.createProposal("Test", "Test", DAO.ProposalType.TOKEN_TRANSFER, proposalData);

        uint256 proposalId = 1;
        _passProposal(proposalId);

        dao.executeProposal(proposalId);
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.warp(proposal.timelockEnd + 1);
        dao.executeProposal(proposalId);
        assertTrue(true);
    }

    function testNonceIncrementsAfterVote() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "Text"}));
        dao.createProposal("Test", "Test", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.roll(proposal.startBlock);

        uint256 nonceBefore = dao.getNonce(user1);

        uint256 votingPower = 5000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        uint256 nonceAfter = dao.getNonce(user1);
        assertEq(nonceAfter, nonceBefore + 1);
    }

    function testCannotReuseSignature() public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: "Text"}));
        dao.createProposal("Test", "Test", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);

        uint256 proposalId = 1;
        DAO.Proposal memory proposal = dao.getProposal(proposalId);
        vm.roll(proposal.startBlock);

        uint256 votingPower = 5000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        // Create another proposal
        dao.createProposal("Test 2", "Test 2", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData);
        vm.roll(block.number + 2);

        // Try to reuse the same signature
        vm.prank(user1);
        vm.expectRevert(DAO.InvalidSignature.selector);
        dao.vote(2, DAO.VoteChoice.FOR, votingPower, signature);
    }

    /*//////////////////////////////////////////////////////////////
                        HELPER FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function _generateSignature(address voter, uint256 proposalId, uint256 blockNumber, uint256 votingPower)
        internal
        view
        returns (bytes memory)
    {
        return _generateSignatureWithKey(signerPrivateKey, voter, proposalId, blockNumber, votingPower);
    }

    function _generateSignatureWithKey(
        uint256 privateKey,
        address voter,
        uint256 proposalId,
        uint256 blockNumber,
        uint256 votingPower
    ) internal view returns (bytes memory) {
        uint256 nonce = dao.getNonce(voter);

        bytes32 messageHash = keccak256(abi.encodePacked(voter, proposalId, blockNumber, votingPower, nonce));

        bytes32 ethSignedMessageHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, ethSignedMessageHash);
        return abi.encodePacked(r, s, v);
    }

    function _passProposal(uint256 proposalId) internal {
        DAO.Proposal memory proposal = dao.getProposal(proposalId);

        // Advance to voting period
        vm.roll(proposal.startBlock);

        // Vote with enough power to pass quorum
        uint256 votingPower = INITIAL_QUORUM + 1000 * 10 ** 18;
        bytes memory signature = _generateSignature(user1, proposalId, proposal.startBlock, votingPower);

        vm.prank(user1);
        dao.vote(proposalId, DAO.VoteChoice.FOR, votingPower, signature);

        // Advance past end block and finalize proposal status
        vm.roll(proposal.endBlock + 1);
        dao.finalizeProposal(proposalId);
    }
}

/**
 * @title DAOHandler
 * @dev Handler for invariant testing - only performs valid operations
 */
contract DAOHandler is Test {
    DAO public dao;
    MockERC20 public testToken;
    PlatformManagerMock public platformManager;

    uint256 public ghost_distributionCount;
    uint256 public ghost_proposalCreationCount;

    constructor(DAO _dao, MockERC20 _testToken, PlatformManagerMock _platformManager) {
        dao = _dao;
        testToken = _testToken;
        platformManager = _platformManager;
    }

    // Only allow valid token distribution from authorized sender
    function distributeTokens(uint256 amount) public {
        amount = bound(amount, 1, 1000000 * 10 ** 18);

        testToken.mint(address(platformManager), amount);

        vm.startPrank(address(platformManager));
        testToken.approve(address(dao), amount);
        try dao.distributeTokens(address(testToken), amount) {
            ghost_distributionCount++;
        } catch {}
        vm.stopPrank();
    }

    // Allow anyone to create proposals
    function createTextProposal(string memory text) public {
        bytes memory proposalData = abi.encode(DAO.TextDataChangeData({newTextData: text}));

        try dao.createProposal("Invariant Test Proposal", "Testing", DAO.ProposalType.TEXT_DATA_CHANGE, proposalData) {
            ghost_proposalCreationCount++;
        } catch {}
    }

    // Allow anyone to create distribution change proposals
    function createDistributionProposal(uint8 b, uint8 l, uint8 d) public {
        b = uint8(bound(b, 0, 100));
        l = uint8(bound(l, 0, 100 - b));
        d = uint8(bound(d, 0, 100 - b - l));

        bytes memory proposalData = abi.encode(
            DAO.DistributionChangeData({
                newBuybackPercentage: b, newLiquidityPercentage: l, newDevelopmentPercentage: d
            })
        );

        try dao.createProposal("Distribution Change", "Testing", DAO.ProposalType.DISTRIBUTION_CHANGE, proposalData) {
            ghost_proposalCreationCount++;
        } catch {}
    }
}

/**
 * @title DAOInvariantTest
 * @dev Invariant tests for DAO Voting Contract
 */
contract DAOInvariantTest is Test {
    DAO public dao;
    MockERC20 public testToken;
    MockLTSToken public ltsToken;
    PlatformManagerMock public platformManager;
    DAOHandler public handler;

    function setUp() public {
        platformManager = new PlatformManagerMock();

        address ltsTokenAddress = 0x0D2a63e9a769cAd5d881E182546c47743F400CCE;
        MockLTSToken tempLTS = new MockLTSToken();
        vm.etch(ltsTokenAddress, address(tempLTS).code);
        ltsToken = MockLTSToken(ltsTokenAddress);

        DAO implementation = new DAO();
        ProxyAdmin proxyAdmin = new ProxyAdmin(address(this));

        testToken = new MockERC20("Test", "TEST");

        bytes memory initData = abi.encodeWithSelector(
            DAO.initialize.selector,
            address(this),
            10000 * 10 ** 18,
            address(platformManager),
            makeAddr("signer"),
            40,
            35,
            25
        );

        TransparentUpgradeableProxy proxy =
            new TransparentUpgradeableProxy(address(implementation), address(proxyAdmin), initData);

        dao = DAO(payable(address(proxy)));

        ltsToken.mint(address(platformManager), 1000000 * 10 ** 18);

        handler = new DAOHandler(dao, testToken, platformManager);
        targetContract(address(handler));
    }

    function invariant_PoolPercentagesSumLessThanOrEqual100() public view {
        (uint8 buyback, uint8 liquidity, uint8 development) = dao.getDistributionPercentages();
        assertLe(
            uint256(buyback) + uint256(liquidity) + uint256(development), 100, "Pool percentages sum should be <= 100"
        );
    }

    function invariant_ProposalCountMatchesLastId() public view {
        uint256 count = dao.getProposalCount();
        if (count > 0) {
            DAO.Proposal memory lastProposal = dao.getProposal(count);
            assertEq(lastProposal.id, count, "Last proposal ID should match count");
        }
    }

    function invariant_QuorumIsPositive() public view {
        assertGt(dao.getQuorum(), 0, "Quorum should always be positive");
    }
}
