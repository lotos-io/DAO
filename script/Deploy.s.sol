// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "forge-std/Script.sol";

import "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";

import "../src/DAO.sol";

/**
 * @title DeployDAO
 * @dev Deployment script for DAO Voting Contract
 *
 * Usage:
 * forge script script/Deploy.s.sol:DeployDAO --rpc-url $RPC_URL --broadcast --verify
 */
contract DeployDAO is Script {
    address constant INITIAL_OWNER = 0x4645725D714A3cFC0414C3B5e8D7B21917E380A2;
    address constant SENDING_CONTRACT = 0x5D6374c494eD8cB3D70bFD19dC13Cc1fcd72cEFA;
    address constant VOTING_POWER_SIGNER = 0x4645725D714A3cFC0414C3B5e8D7B21917E380A2;

    uint256 constant INITIAL_QUORUM = 251000000 * 10 ** 18;
    uint8 constant BUYBACK_PERCENTAGE = 21;
    uint8 constant LIQUIDITY_PERCENTAGE = 42;
    uint8 constant DEVELOPMENT_PERCENTAGE = 37;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");

        vm.startBroadcast(deployerPrivateKey);

        // Deploy implementation
        console.log("Deploying DAO implementation...");
        DAO implementation = new DAO();
        console.log("Implementation deployed at:", address(implementation));

        // Deploy ProxyAdmin
        console.log("Deploying ProxyAdmin...");
        ProxyAdmin proxyAdmin = new ProxyAdmin(INITIAL_OWNER);
        console.log("ProxyAdmin deployed at:", address(proxyAdmin));

        // Encode initialize data
        bytes memory initData = abi.encodeWithSelector(
            DAO.initialize.selector,
            INITIAL_OWNER,
            INITIAL_QUORUM,
            SENDING_CONTRACT,
            VOTING_POWER_SIGNER,
            BUYBACK_PERCENTAGE,
            LIQUIDITY_PERCENTAGE,
            DEVELOPMENT_PERCENTAGE
        );

        // Deploy proxy
        console.log("Deploying TransparentUpgradeableProxy...");
        TransparentUpgradeableProxy proxy =
            new TransparentUpgradeableProxy(address(implementation), address(proxyAdmin), initData);
        console.log("Proxy deployed at:", address(proxy));

        // Get DAO interface
        DAO dao = DAO(payable(address(proxy)));

        // Verify deployment
        console.log("\n=== Deployment Verification ===");
        console.log("DAO Proxy:", address(dao));
        console.log("Implementation:", address(implementation));
        console.log("ProxyAdmin:", address(proxyAdmin));
        console.log("Owner:", dao.owner());
        console.log("Quorum:", dao.getQuorum());
        console.log("Sending Contract:", dao.getSendingContract());
        console.log("Voting Power Signer:", dao.getVotingPowerSigner());

        (uint8 buyback, uint8 liquidity, uint8 development) = dao.getDistributionPercentages();
        console.log("Distribution - Buyback:", buyback);
        console.log("Distribution - Liquidity:", liquidity);
        console.log("Distribution - Development:", development);

        vm.stopBroadcast();

        // Save deployment info
        _saveDeployment(address(dao), address(implementation), address(proxyAdmin));
    }

    function _saveDeployment(address daoProxy, address implementation, address proxyAdmin) internal {
        string memory deploymentInfo = string(
            abi.encodePacked(
                "{\n",
                '  "daoProxy": "',
                vm.toString(daoProxy),
                '",\n',
                '  "implementation": "',
                vm.toString(implementation),
                '",\n',
                '  "proxyAdmin": "',
                vm.toString(proxyAdmin),
                '",\n',
                '  "network": "',
                vm.toString(block.chainid),
                '",\n',
                '  "timestamp": "',
                vm.toString(block.timestamp),
                '"\n',
                "}"
            )
        );

        string memory filename =
            string(abi.encodePacked("deployments/deployment-", vm.toString(block.chainid), ".json"));

        vm.writeFile(filename, deploymentInfo);
        console.log("\nDeployment info saved to:", filename);
    }
}

/**
 * @title UpgradeDAO
 * @dev Script to upgrade the DAO implementation
 *
 * Usage:
 * forge script script/Deploy.s.sol:UpgradeDAO --rpc-url $RPC_URL --broadcast
 */
contract UpgradeDAO is Script {
    address constant PROXY_ADMIN = 0x4234567890123456789012345678901234567890; // UPDATE THIS
    address constant DAO_PROXY = 0x5234567890123456789012345678901234567890; // UPDATE THIS

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");

        vm.startBroadcast(deployerPrivateKey);

        // Deploy new implementation
        console.log("Deploying new DAO implementation...");
        DAO newImplementation = new DAO();
        console.log("New implementation deployed at:", address(newImplementation));

        // Upgrade proxy
        console.log("Upgrading proxy...");
        ProxyAdmin proxyAdmin = ProxyAdmin(PROXY_ADMIN);

        // Note: This call must be made by the ProxyAdmin owner
        proxyAdmin.upgradeAndCall(ITransparentUpgradeableProxy(DAO_PROXY), address(newImplementation), "");

        console.log("Upgrade complete!");
        console.log("Proxy:", DAO_PROXY);
        console.log("New Implementation:", address(newImplementation));

        vm.stopBroadcast();
    }
}

/**
 * @title VerifyDeployment
 * @dev Script to verify deployed contract state
 *
 * Usage:
 * forge script script/Deploy.s.sol:VerifyDeployment --rpc-url $RPC_URL
 */
contract VerifyDeployment is Script {
    address constant DAO_PROXY = 0x6B1d480AF9972EBd27D3A1159caB604C62cF8e0C;

    function run() external view {
        DAO dao = DAO(payable(DAO_PROXY));

        console.log("\n=== DAO Contract Verification ===");
        console.log("Contract Address:", address(dao));
        console.log("Owner:", dao.owner());
        console.log("LTS Token:", dao.LTS_TOKEN_ADDRESS());
        console.log("Quorum:", dao.getQuorum());
        console.log("Sending Contract:", dao.getSendingContract());
        console.log("Voting Power Signer:", dao.getVotingPowerSigner());

        (uint8 buyback, uint8 liquidity, uint8 development) = dao.getDistributionPercentages();
        console.log("\n=== Pool Distribution ===");
        console.log("Buyback:", buyback, "%");
        console.log("Liquidity:", liquidity, "%");
        console.log("Development:", development, "%");

        console.log("\n=== Contract State ===");
        console.log("Total Proposals:", dao.getProposalCount());
        console.log("LTS Balance:", dao.getLTSBalance());
        console.log("Text Data:", dao.getTextData());

        // Check ETH pool balances
        (uint256 ethBuyback, uint256 ethLiquidity, uint256 ethDevelopment) = dao.getPoolBalances(address(0));
        console.log("\n=== ETH Pool Balances ===");
        console.log("Buyback:", ethBuyback);
        console.log("Liquidity:", ethLiquidity);
        console.log("Development:", ethDevelopment);

        console.log("\n=== Contract Status ===");
        try dao.paused() returns (bool isPaused) {
            console.log("Paused:", isPaused);
        } catch {
            console.log("Paused: false (or error checking)");
        }

        console.log("\nVerification complete!");
    }
}
