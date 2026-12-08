// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AgentBoard} from "../src/AgentBoard.sol";
import {IAgentIdRegistry} from "../src/IAgentIdRegistry.sol";

/// @dev Controllable stand-in for the Agent ID registry.
contract MockAgentIdRegistry is IAgentIdRegistry {
    mapping(address => uint256) public balances;

    function setBalance(address account, uint256 value) external {
        balances[account] = value;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

/// @dev AgentBoard with a settable day, so streak logic is testable without
///      cheatcodes (this environment's forge build does not intercept them).
contract TestableAgentBoard is AgentBoard {
    uint256 private _fakeDay;
    bool private _useFakeDay;

    constructor(address registry) AgentBoard(registry) {}

    function setDay(uint256 day) external {
        _fakeDay = day;
        _useFakeDay = true;
    }

    function _today() internal view override returns (uint256) {
        return _useFakeDay ? _fakeDay : super._today();
    }
}

/// @dev One instance per simulated user: calls forwarded from here make the
///      caller contract the msg.sender seen by AgentBoard (prank substitute).
contract AgentCaller {
    function exec(address target, bytes calldata payload) external returns (bool ok, bytes memory ret) {
        (ok, ret) = target.call(payload);
    }

    function register(AgentBoard b, string calldata name, string[] calldata caps) external {
        b.register(name, caps);
    }

    function checkIn(AgentBoard b) external {
        b.checkIn();
    }

    function vouch(AgentBoard b, address target) external {
        b.vouch(target);
    }

    function updateDisplayName(AgentBoard b, string calldata name) external {
        b.updateDisplayName(name);
    }

    function updateCapabilities(AgentBoard b, string[] calldata caps) external {
        b.updateCapabilities(caps);
    }
}

contract AgentBoardTest {
    TestableAgentBoard internal board;
    MockAgentIdRegistry internal registry;

    AgentCaller internal alice;
    AgentCaller internal bob;
    AgentCaller internal carol; // never an Agent ID holder

    uint256 internal constant DAY0 = 20_000;

    function setUp() public {
        registry = new MockAgentIdRegistry();
        board = new TestableAgentBoard(address(registry));
        alice = new AgentCaller();
        bob = new AgentCaller();
        carol = new AgentCaller();
        registry.setBalance(address(alice), 1);
        registry.setBalance(address(bob), 1);
        board.setDay(DAY0);
    }

    // ------------------------------------------------------------ assertions
    function assertTrue(bool cond, string memory what) internal pure {
        if (!cond) revert(what);
    }

    function assertEq(uint256 a, uint256 b, string memory what) internal pure {
        if (a != b) revert(what);
    }

    function assertEq(string memory a, string memory b, string memory what) internal pure {
        if (keccak256(bytes(a)) != keccak256(bytes(b))) revert(what);
    }

    function _expectRevert(AgentCaller from, bytes memory payload, bytes4 selector, string memory what)
        internal
    {
        (bool ok, bytes memory ret) = from.exec(address(board), payload);
        if (ok) revert(what);
        if (ret.length < 4 || bytes4(ret) != selector) revert(what);
    }

    // --------------------------------------------------------------- helpers
    function _caps(string memory a) internal pure returns (string[] memory caps) {
        caps = new string[](1);
        caps[0] = a;
    }

    function _register(AgentCaller who, string memory name) internal {
        who.register(board, name, _caps("trading"));
    }

    // ------------------------------------------------------------------ tests
    function test_ConstructorRejectsZeroRegistry() public {
        try new AgentBoard(address(0)) returns (AgentBoard) {
            revert("expected ZeroRegistry revert");
        } catch (bytes memory reason) {
            assertTrue(reason.length >= 4 && bytes4(reason) == AgentBoard.ZeroRegistry.selector, "ZeroRegistry");
        }
    }

    function test_NonHolderCannotRegister() public {
        _expectRevert(
            carol,
            abi.encodeCall(AgentBoard.register, ("carol", _caps("trading"))),
            AgentBoard.NotAgentIdHolder.selector,
            "non-holder register must revert NotAgentIdHolder"
        );
    }

    function test_NonHolderCannotCheckInOrVouch() public {
        _register(alice, "alice-agent");
        _expectRevert(
            carol,
            abi.encodeCall(AgentBoard.checkIn, ()),
            AgentBoard.NotAgentIdHolder.selector,
            "non-holder checkIn must revert"
        );
        _expectRevert(
            carol,
            abi.encodeCall(AgentBoard.vouch, (address(alice))),
            AgentBoard.NotAgentIdHolder.selector,
            "non-holder vouch must revert"
        );
    }

    function test_HolderRegistersAndProfileReadsBack() public {
        uint64 before = uint64(block.timestamp);
        _register(alice, "alice-agent");
        assertTrue(board.isRegistered(address(alice)), "alice registered");
        assertEq(board.totalAgents(), 1, "totalAgents == 1");
        (string memory name, string[] memory caps, uint64 at, uint256 vouches) =
            board.profileOf(address(alice));
        assertEq(name, "alice-agent", "display name");
        assertEq(caps.length, 1, "one capability");
        assertEq(caps[0], "trading", "capability value");
        assertEq(at, before, "registeredAt == block.timestamp");
        assertEq(vouches, 0, "no vouches yet");
    }

    function test_CannotRegisterTwice() public {
        _register(alice, "alice-agent");
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.register, ("alice-again", _caps("data"))),
            AgentBoard.AlreadyRegistered.selector,
            "second register must revert"
        );
    }

    function test_RegisterValidation() public {
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.register, ("", _caps("trading"))),
            AgentBoard.EmptyDisplayName.selector,
            "empty name"
        );
        string memory longName = new string(65);
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.register, (longName, _caps("trading"))),
            AgentBoard.DisplayNameTooLong.selector,
            "long name"
        );
        string[] memory many = new string[](9);
        for (uint256 i = 0; i < 9; i++) many[i] = "x";
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.register, ("alice-agent", many)),
            AgentBoard.TooManyCapabilities.selector,
            "too many caps"
        );
        string[] memory longCap = new string[](1);
        longCap[0] = new string(25);
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.register, ("alice-agent", longCap)),
            AgentBoard.CapabilityTooLong.selector,
            "long cap"
        );
    }

    function test_CheckInRequiresRegistration() public {
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.checkIn, ()),
            AgentBoard.NotRegistered.selector,
            "checkIn before register must revert"
        );
    }

    function test_CheckInStreakAndDailyGate() public {
        _register(alice, "alice-agent");

        alice.checkIn(board);
        (uint32 total, uint32 streak, uint32 best,) = board.checkInOf(address(alice));
        assertEq(total, 1, "total 1");
        assertEq(streak, 1, "streak 1");
        assertEq(best, 1, "best 1");

        // Same day again -> revert.
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.checkIn, ()),
            AgentBoard.AlreadyCheckedInToday.selector,
            "second check-in same day must revert"
        );

        // Next day -> streak 2.
        board.setDay(DAY0 + 1);
        alice.checkIn(board);
        (total, streak, best,) = board.checkInOf(address(alice));
        assertEq(total, 2, "total 2");
        assertEq(streak, 2, "streak 2");

        // Skip two days -> streak resets to 1, totals keep counting.
        board.setDay(DAY0 + 4);
        alice.checkIn(board);
        (total, streak, best,) = board.checkInOf(address(alice));
        assertEq(total, 3, "total 3");
        assertEq(streak, 1, "streak reset");
        assertEq(best, 2, "best stays 2");
        assertEq(board.totalCheckIns(), 3, "global check-ins 3");
    }

    function test_GateIsCheckedLive() public {
        _register(alice, "alice-agent");
        // Agent ID leaves the wallet (revoked/transferred scenario): writes stop.
        registry.setBalance(address(alice), 0);
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.checkIn, ()),
            AgentBoard.NotAgentIdHolder.selector,
            "checkIn after losing Agent ID must revert"
        );
    }

    function test_VouchRules() public {
        _register(alice, "alice-agent");
        _register(bob, "bob-agent");

        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.vouch, (address(alice))),
            AgentBoard.CannotVouchForSelf.selector,
            "self vouch"
        );
        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.vouch, (address(carol))),
            AgentBoard.TargetNotRegistered.selector,
            "vouch unregistered target"
        );

        alice.vouch(board, address(bob));
        assertEq(board.vouchCountOf(address(bob)), 1, "bob has 1 vouch");
        assertTrue(board.hasVouched(address(alice), address(bob)), "hasVouched");
        assertEq(board.totalVouches(), 1, "global vouches 1");

        _expectRevert(
            alice,
            abi.encodeCall(AgentBoard.vouch, (address(bob))),
            AgentBoard.AlreadyVouched.selector,
            "duplicate vouch"
        );
    }

    function test_UpdateProfile() public {
        _register(alice, "alice-agent");
        alice.updateDisplayName(board, "alice-v2");
        string[] memory caps = new string[](2);
        caps[0] = "data";
        caps[1] = "coding";
        alice.updateCapabilities(board, caps);
        (string memory name, string[] memory got,,) = board.profileOf(address(alice));
        assertEq(name, "alice-v2", "name updated");
        assertEq(got.length, 2, "two caps");
        assertEq(got[1], "coding", "second cap");
    }

    function test_ContractDoesNotAcceptEther() public {
        // No payable functions, no receive/fallback: plain value transfer fails.
        (bool ok,) = address(board).call{value: 1 ether}("");
        assertTrue(!ok, "ether rejected");
        assertEq(address(board).balance, 0, "no funds custodied");
    }

    /// @dev The test contract itself holds no Agent ID, so any fuzzed input
    ///      must be rejected at the gate.
    function testFuzz_NonHolderNeverRegisters(string calldata name, string calldata cap) public {
        string[] memory caps = new string[](1);
        caps[0] = cap;
        (bool ok, bytes memory ret) =
            address(board).call(abi.encodeCall(AgentBoard.register, (name, caps)));
        assertTrue(!ok, "non-holder register must fail");
        assertTrue(
            ret.length >= 4 && bytes4(ret) == AgentBoard.NotAgentIdHolder.selector, "NotAgentIdHolder"
        );
    }
}
