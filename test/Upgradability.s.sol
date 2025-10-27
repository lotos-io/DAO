// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "forge-std/Script.sol";

import "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";

import "../src/DAO.sol";

contract DAOV1 is DAO {
    function version() public pure returns (string memory) {
        return "1.0.0";
    }
}

contract DAOV2 is DAO {
    function version() public pure returns (string memory) {
        return "2.0.0";
    }
}

contract DAOV3 is DAO {
    /// @custom:storage-location erc7201:dao.voting.v3
    struct DAOVotingV3Storage {
        uint256 executionDelay;
        uint256 proposalThreshold;
        uint256 upgradeTimestamp;
        uint256 v3ProposalCount;
    }

    bytes32 private constant DAOVotingV3StorageLocation =
        0x3333333333333333333333333333333333333333333333333333333333333300;

    function _getDAOVotingV3Storage() private pure returns (DAOVotingV3Storage storage $) {
        assembly {
            $.slot := DAOVotingV3StorageLocation
        }
    }

    event V3Initialized(uint256 executionDelay, uint256 proposalThreshold, uint256 timestamp);
    event ExecutionDelayUpdated(uint256 oldDelay, uint256 newDelay);
    event ProposalThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);

    function initializeV3(uint256 executionDelay_, uint256 proposalThreshold_) public reinitializer(3) {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        $.executionDelay = executionDelay_;
        $.proposalThreshold = proposalThreshold_;
        $.upgradeTimestamp = block.timestamp;
        $.v3ProposalCount = 0;
        emit V3Initialized(executionDelay_, proposalThreshold_, block.timestamp);
    }

    function version() public pure returns (string memory) {
        return "3.0.0";
    }

    function getExecutionDelay() public view returns (uint256) {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        return $.executionDelay;
    }

    function getProposalThreshold() public view returns (uint256) {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        return $.proposalThreshold;
    }

    function getV3UpgradeTimestamp() public view returns (uint256) {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        return $.upgradeTimestamp;
    }

    function getV3ProposalCount() public view returns (uint256) {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        return $.v3ProposalCount;
    }

    function updateExecutionDelay(uint256 newDelay) external onlyOwner {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        uint256 oldDelay = $.executionDelay;
        $.executionDelay = newDelay;
        emit ExecutionDelayUpdated(oldDelay, newDelay);
    }

    function updateProposalThreshold(uint256 newThreshold) external onlyOwner {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        uint256 oldThreshold = $.proposalThreshold;
        $.proposalThreshold = newThreshold;
        emit ProposalThresholdUpdated(oldThreshold, newThreshold);
    }

    function getV3Config()
        external
        view
        returns (uint256 executionDelay, uint256 proposalThreshold, uint256 upgradeTimestamp, uint256 v3ProposalCount)
    {
        DAOVotingV3Storage storage $ = _getDAOVotingV3Storage();
        return ($.executionDelay, $.proposalThreshold, $.upgradeTimestamp, $.v3ProposalCount);
    }
}

contract DeployFreshAndTestUpgrade is Script {
    // State variables to avoid stack too deep
    address public proxyAddress;
    address public proxyAdminAddress;
    address public implV1Address;
    address public implV2Address;
    address public implV3Address;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address owner = vm.addr(pk);

        vm.startBroadcast(pk);

        console.log("=== V1 -> V2 -> V3 Upgrade Test ===\n");

        _deployV1(owner);

        _verifyV1();

        _upgradeToV2();

        _verifyV2();

        _upgradeToV3();

        _verifyV3();

        _testV3Functions();

        vm.stopBroadcast();

        _printSummary();
    }

    function _deployV1(address owner) internal {
        console.log("\n=== STEP 1: Deploy V1 ===");

        DAOV1 implV1 = new DAOV1();
        implV1Address = address(implV1);
        console.log("V1 Implementation:", implV1Address);

        ProxyAdmin admin = new ProxyAdmin(owner);
        proxyAdminAddress = address(admin);
        console.log("ProxyAdmin:", proxyAdminAddress);

        bytes memory initData = abi.encodeWithSelector(
            DAO.initialize.selector, owner, 10000 * 10 ** 18, makeAddr("sender"), makeAddr("signer"), 40, 35, 25
        );

        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(implV1Address, proxyAdminAddress, initData);
        proxyAddress = address(proxy);
        console.log("Proxy:", proxyAddress);
    }

    function _verifyV1() internal view {
        console.log("\n=== STEP 2: Verify V1 ===");
        DAOV1 dao = DAOV1(proxyAddress);
        console.log("Version:", dao.version());
        console.log("Quorum:", dao.getQuorum());
    }

    function _upgradeToV2() internal {
        console.log("\n=== STEP 3: Upgrade to V2 ===");

        DAOV2 implV2 = new DAOV2();
        implV2Address = address(implV2);
        console.log("V2 Implementation:", implV2Address);

        ProxyAdmin(proxyAdminAddress).upgradeAndCall(ITransparentUpgradeableProxy(proxyAddress), implV2Address, "");
        console.log("Upgraded to V2!");
    }

    function _verifyV2() internal view {
        console.log("\n=== STEP 4: Verify V2 ===");
        DAOV2 dao = DAOV2(proxyAddress);
        console.log("Version:", dao.version());
        console.log("Quorum:", dao.getQuorum());
    }

    function _upgradeToV3() internal {
        console.log("\n=== STEP 5: Upgrade to V3 with New Storage ===");

        DAOV3 implV3 = new DAOV3();
        implV3Address = address(implV3);
        console.log("V3 Implementation:", implV3Address);

        uint256 executionDelay = 1 days;
        uint256 proposalThreshold = 1000 * 10 ** 18;

        bytes memory v3InitData = abi.encodeWithSelector(DAOV3.initializeV3.selector, executionDelay, proposalThreshold);

        console.log("Initializing V3 with:");
        console.log("  Execution Delay: 1 day");
        console.log("  Proposal Threshold: 1000 LTS");

        ProxyAdmin(proxyAdminAddress)
            .upgradeAndCall(ITransparentUpgradeableProxy(proxyAddress), implV3Address, v3InitData);
        console.log("Upgraded to V3 with initialization!");
    }

    function _verifyV3() internal view {
        console.log("\n=== STEP 6: Verify V3 ===");
        DAOV3 dao = DAOV3(proxyAddress);

        console.log("Version:", dao.version());
        console.log("Quorum (unchanged):", dao.getQuorum());
        console.log("\nNew V3 Features:");
        console.log("  Execution Delay:", dao.getExecutionDelay());
        console.log("  Proposal Threshold:", dao.getProposalThreshold() / 10 ** 18, "LTS");
        console.log("  Upgrade Timestamp:", dao.getV3UpgradeTimestamp());
    }

    function _testV3Functions() internal {
        console.log("\n=== STEP 7: Test V3 Functions ===");
        DAOV3 dao = DAOV3(proxyAddress);

        // Update execution delay
        dao.updateExecutionDelay(2 days);
        console.log("Updated Execution Delay to:", dao.getExecutionDelay());

        // Update proposal threshold
        dao.updateProposalThreshold(5000 * 10 ** 18);
        console.log("Updated Proposal Threshold to:", dao.getProposalThreshold() / 10 ** 18, "LTS");
    }

    function _printSummary() internal view {
        console.log("\n=== SUMMARY ===");
        console.log("Proxy:", proxyAddress);
        console.log("ProxyAdmin:", proxyAdminAddress);
        console.log("V1:", implV1Address);
        console.log("V2:", implV2Address);
        console.log("V3:", implV3Address);
        console.log("\nAll upgrades successful!");
    }
}
