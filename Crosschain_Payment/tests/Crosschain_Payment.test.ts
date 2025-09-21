import { describe, it, expect, beforeEach } from 'vitest';
import { Cl } from '@stacks/transactions';

const accounts = simnet.getAccounts();
const deployer = accounts.get('deployer')!;
const alice = accounts.get('wallet_1')!;
const bob = accounts.get('wallet_2')!;
const relayer = accounts.get('wallet_3')!;

const contractName = 'crosschain-payment';

describe('Cross-Chain Payment Orchestrator', () => {
  beforeEach(() => {
    // Reset simnet state before each test
    simnet.setEpoch(2.1);
  });

  describe('Payment Initialization', () => {
    it('should successfully initiate a cross-chain payment', () => {
      // First deposit funds for Alice
      const depositResult = simnet.callPublicFn(
        contractName,
        'deposit',
        [Cl.uint(5000000)], // 5 STX
        alice
      );
      expect(depositResult.result).toBeOk(Cl.bool(true));

      // Initiate payment
      const initiateResult = simnet.callPublicFn(
        contractName,
        'initiate-payment',
        [
          Cl.principal(bob),              // recipient
          Cl.uint(1000000),               // amount (1 STX)
          Cl.stringAscii('ethereum'),     // target chain
          Cl.stringAscii('0x123abc'),     // target address
          Cl.uint(7200)                   // duration (2 hours)
        ],
        alice
      );

      expect(initiateResult.result).toBeOk(Cl.uint(0)); // First payment ID should be 0

      // Check payment was created
      const paymentResult = simnet.callReadOnlyFn(
        contractName,
        'get-payment',
        [Cl.uint(0)],
        alice
      );

      expect(paymentResult.result).toBeSome();
      const payment = paymentResult.result.value.data;
      expect(payment.sender).toBePrincipal(alice);
      expect(payment.recipient).toBePrincipal(bob);
      expect(payment.amount).toBeUint(1000000);
      expect(payment.status).toBeUint(0); // pending status
    });

    it('should fail with insufficient balance', () => {
      const result = simnet.callPublicFn(
        contractName,
        'initiate-payment',
        [
          Cl.principal(bob),
          Cl.uint(1000000),
          Cl.stringAscii('ethereum'),
          Cl.stringAscii('0x123abc'),
          Cl.uint(7200)
        ],
        alice
      );

      expect(result.result).toBeErr(Cl.uint(107)); // insufficient balance error
    });

    it('should fail with amount below minimum', () => {
      // Deposit funds first
      simnet.callPublicFn(contractName, 'deposit', [Cl.uint(5000000)], alice);

      const result = simnet.callPublicFn(
        contractName,
        'initiate-payment',
        [
          Cl.principal(bob),
          Cl.uint(500000),                // Below minimum (1 STX)
          Cl.stringAscii('ethereum'),
          Cl.stringAscii('0x123abc'),
          Cl.uint(7200)
        ],
        alice
      );

      expect(result.result).toBeErr(Cl.uint(103)); // invalid amount error
    });
  });

  describe('Relayer Operations', () => {
    it('should register a relayer successfully', () => {
      // Deposit stake for relayer
      const depositResult = simnet.callPublicFn(
        contractName,
        'deposit',
        [Cl.uint(10000000)], // 10 STX
        relayer
      );
      expect(depositResult.result).toBeOk(Cl.bool(true));

      // Register as relayer
      const registerResult = simnet.callPublicFn(
        contractName,
        'register-relayer',
        [Cl.uint(5000000)], // 5 STX stake
        relayer
      );

      expect(registerResult.result).toBeOk(Cl.bool(true));

      // Check relayer info
      const relayerInfo = simnet.callReadOnlyFn(
        contractName,
        'get-relayer-info',
        [Cl.principal(relayer)],
        relayer
      );

      expect(relayerInfo.result).toBeSome();
      const info = relayerInfo.result.value.data;
      expect(info['is-active']).toBeBool(true);
      expect(info['stake-amount']).toBeUint(5000000);
      expect(info['reputation-score']).toBeUint(50);
    });

    it('should allow relayer to claim payment', () => {
      // Setup: deposit funds, register relayer, create payment
      simnet.callPublicFn(contractName, 'deposit', [Cl.uint(5000000)], alice);
      simnet.callPublicFn(contractName, 'deposit', [Cl.uint(10000000)], relayer);
      simnet.callPublicFn(contractName, 'register-relayer', [Cl.uint(5000000)], relayer);
      
      simnet.callPublicFn(
        contractName,
        'initiate-payment',
        [
          Cl.principal(bob),
          Cl.uint(1000000),
          Cl.stringAscii('ethereum'),
          Cl.stringAscii('0x123abc'),
          Cl.uint(7200)
        ],
        alice
      );

      // Claim payment
      const claimResult = simnet.callPublicFn(
        contractName,
        'claim-payment',
        [Cl.uint(0)],
        relayer
      );

      expect(claimResult.result).toBeOk(Cl.bool(true));

      // Check payment status changed to locked
      const payment = simnet.callReadOnlyFn(
        contractName,
        'get-payment',
        [Cl.uint(0)],
        alice
      );

      const paymentData = payment.result.value.data;
      expect(paymentData.status).toBeUint(1); // locked status
      expect(paymentData.relayer).toBeSome(Cl.principal(relayer));
    });
  });

  describe('Payment Completion', () => {
    it('should complete payment with proof submission', () => {
      // Setup complete payment flow
      simnet.callPublicFn(contractName, 'deposit', [Cl.uint(5000000)], alice);
      simnet.callPublicFn(contractName, 'deposit', [Cl.uint(10000000)], relayer);
      simnet.callPublicFn(contractName, 'register-relayer', [Cl.uint(5000000)], relayer);
      
      simnet.callPublicFn(
        contractName,
        'initiate-payment',
        [
          Cl.principal(bob),
          Cl.uint(1000000),
          Cl.stringAscii('ethereum'),
          Cl.stringAscii('0x123abc'),
          Cl.uint(7200)
        ],
        alice
      );

      simnet.callPublicFn(contractName, 'claim-payment', [Cl.uint(0)], relayer);

      // Submit completion proof
      const proof = new Uint8Array(32).fill(1); // Mock proof
      const completeResult = simnet.callPublicFn(
        contractName,
        'submit-completion-proof',
        [Cl.uint(0), Cl.buffer(proof)],
        relayer
      );

      expect(completeResult.result).toBeOk(Cl.bool(true));

      // Check payment completed
      const payment = simnet.callReadOnlyFn(
        contractName,
        'get-payment',
        [Cl.uint(0)],
        alice
      );

      const paymentData = payment.result.value.data;
      expect(paymentData.status).toBeUint(2); // completed status

      // Check balances updated (relayer got fee, recipient got payment minus fee)
      const relayerBalance = simnet.callReadOnlyFn(
        contractName,
        'get-user-balance',
        [Cl.principal(relayer)],
        relayer
      );
      const recipientBalance = simnet.callReadOnlyFn(
        contractName,
        'get-user-balance',
        [Cl.principal(bob)],
        bob
      );

      expect(relayerBalance.result).toBeUint(10000); // 1% fee of 1000000
      expect(recipientBalance.result).toBeUint(990000); // 1000000 - 10000 fee
    });
  });

  describe('Balance Management', () => {
    it('should handle deposits and withdrawals correctly', () => {
      // Test deposit
      const depositResult = simnet.callPublicFn(
        contractName,
        'deposit',
        [Cl.uint(2000000)],
        alice
      );
      expect(depositResult.result).toBeOk(Cl.bool(true));

      // Check balance
      const balance = simnet.callReadOnlyFn(
        contractName,
        'get-user-balance',
        [Cl.principal(alice)],
        alice
      );
      expect(balance.result).toBeUint(2000000);

      // Test withdrawal
      const withdrawResult = simnet.callPublicFn(
        contractName,
        'withdraw',
        [Cl.uint(1000000)],
        alice
      );
      expect(withdrawResult.result).toBeOk(Cl.bool(true));

      // Check updated balance
      const newBalance = simnet.callReadOnlyFn(
        contractName,
        'get-user-balance',
        [Cl.principal(alice)],
        alice
      );
      expect(newBalance.result).toBeUint(1000000);
    });

    it('should fail withdrawal with insufficient balance', () => {
      const result = simnet.callPublicFn(
        contractName,
        'withdraw',
        [Cl.uint(1000000)],
        alice
      );
      expect(result.result).toBeErr(Cl.uint(107)); // insufficient balance
    });
  });

  describe('Contract Configuration', () => {
    it('should return correct contract configuration', () => {
      const config = simnet.callReadOnlyFn(
        contractName,
        'get-contract-config',
        [],
        deployer
      );

      const configData = config.result.data;
      expect(configData['min-escrow-amount']).toBeUint(1000000);
      expect(configData['relayer-fee-rate']).toBeUint(100); // 1%
      expect(configData['is-paused']).toBeBool(false);
    });

    it('should allow owner to pause contract', () => {
      const pauseResult = simnet.callPublicFn(
        contractName,
        'set-contract-paused',
        [Cl.bool(true)],
        deployer
      );
      expect(pauseResult.result).toBeOk(Cl.bool(true));

      // Check config updated
      const config = simnet.callReadOnlyFn(
        contractName,
        'get-contract-config',
        [],
        deployer
      );
      expect(config.result.data['is-paused']).toBeBool(true);
    });

    it('should prevent non-owner from pausing contract', () => {
      const result = simnet.callPublicFn(
        contractName,
        'set-contract-paused',
        [Cl.bool(true)],
        alice
      );
      expect(result.result).toBeErr(Cl.uint(100)); // owner-only error
    });
  });
});