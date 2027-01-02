import { describe, expect, it } from "vitest";
import { accountDetails, duplicateAccountNumberWarning, summarizeAccount } from "../../src/awardwallet/format.js";
import type { Account } from "../../src/awardwallet/types.js";

const holder = { type: "connectedUser" as const, id: 1, name: "Example User" };
const account = (overrides: Partial<Account> = {}): Account => ({
  accountId: 42,
  code: "goldpassport",
  displayName: "Hyatt (World of Hyatt)",
  kind: "Hotels",
  login: "123456789A",
  owner: "Example Family Member",
  balance: "0",
  balanceRaw: 0,
  errorCode: 1,
  ...overrides,
});

describe("loyalty membership number selection", () => {
  it("prefers account-specific Hyatt member login over a conflicting scraped property in both views", () => {
    const a = account({ properties: [{ name: "Gold Passport #", kind: 1, value: "Z87654321B" }] });
    for (const view of [summarizeAccount(a, holder), accountDetails(a, holder, 0, 0)]) {
      expect(view).toMatchObject({
        accountNumber: "123456789A",
        accountNumberSource: "login",
        accountNumberWarning: expect.stringContaining("conflicting"),
      });
    }
    expect(accountDetails(a, holder, 0, 0).properties).toContainEqual({
      name: "Gold Passport #", kind: "account number", value: "Z87654321B",
    });
  });

  it("supports an alphabetic-prefix Hyatt member login without a conflicting property", () => {
    const a = account({ login: "Z87654321B" });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "Z87654321B", accountNumberSource: "login" });
    expect(summarizeAccount(a, holder).accountNumberWarning).toBeUndefined();
  });

  it("keeps the tracked membership number when a Hyatt login is a username", () => {
    const a = account({ login: "example_user", properties: [{ name: "Gold Passport #", kind: 1, value: "123456789A" }] });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "123456789A", accountNumberSource: "property" });
  });

  it("does not override other providers' tracked numbers with their login", () => {
    const a = account({ code: "delta", login: "example_user", properties: [{ name: "SkyMiles #", kind: 1, value: "1234567890" }] });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "1234567890", accountNumberSource: "property" });
  });
  it("handles numeric logins returned by the API without breaking a whole account list", () => {
    const rawLogin = 123456789 as unknown as string;
    const a = account({ code: "delta", login: rawLogin, properties: [{ name: "SkyMiles #", kind: 1, value: "9876543210" }] });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "9876543210", accountNumberSource: "property" });
    expect(accountDetails(a, holder, 0, 0)).toMatchObject({ login: "123456789", accountNumber: "9876543210" });
    expect(summarizeAccount({ ...a, properties: [] }, holder)).toMatchObject({ accountNumber: "123456789", accountNumberSource: "login" });
  });

  it("handles numeric properties and ignores malformed login objects", () => {
    const a = account({ code: "delta", login: {} as unknown as string, properties: [{ name: "SkyMiles #", kind: 1, value: 123456789 as unknown as string }] });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "123456789", accountNumberSource: "property" });
    expect(summarizeAccount({ ...a, properties: [] }, holder).accountNumber).toBeUndefined();
  });
  it("does not present a legacy United login as a current membership number", () => {
    const a = account({ code: "mileageplus", login: "01234567890" });
    const summary = summarizeAccount(a, holder);
    const detail = accountDetails(a, holder, 0, 0);
    expect(summary.accountNumber).toBeUndefined();
    expect(detail.accountNumber).toBeUndefined();
    expect(detail.login).toBe("01234567890");
    expect(summary.accountNumberWarning).toMatch(/legacy 11-digit United/);
  });

  it("keeps a current United property or an eight-character login", () => {
    const a = account({ code: "mileageplus", login: "01234567890", properties: [{ name: "Account number", kind: 1, value: "AB123456" }] });
    expect(summarizeAccount(a, holder)).toMatchObject({ accountNumber: "AB123456", accountNumberSource: "property" });
    expect(summarizeAccount({ ...a, login: "CD987654", properties: [] }, holder)).toMatchObject({ accountNumber: "CD987654", accountNumberSource: "login" });
    expect(summarizeAccount({ ...a, login: "CD987654", properties: [{ name: "Account number", kind: 1, value: "01234567890" }] }, holder)).toMatchObject({ accountNumber: "CD987654", accountNumberSource: "login", accountNumberWarning: expect.stringContaining("legacy") });
  });

  it("does not label an email login as a membership number when no property exists", () => {
    const a = account({ code: "british", login: "traveler@example.com" });
    expect(summarizeAccount(a, holder).accountNumber).toBeUndefined();
    expect(summarizeAccount(a, holder).accountNumberWarning).toMatch(/email login/);
    expect(accountDetails(a, holder, 0, 0).login).toBe("traveler@example.com");
  });

  it("flags same-program duplicate numbers for distinct owners, not different programs or repeated records", () => {
    const a = summarizeAccount(account({ accountId: 1, code: "british", owner: "Example One", login: "one@example.com", properties: [{ name: "Membership no", kind: 1, value: "12345678" }] }), holder);
    const b = { ...a, accountId: 2, owner: "Example Two" };
    expect(duplicateAccountNumberWarning(a, [a, b])).toMatch(/another owner/);
    expect(duplicateAccountNumberWarning(b, [a, b])).toMatch(/another owner/);
    expect(duplicateAccountNumberWarning(a, [a, { ...b, programCode: "other" }])).toBeUndefined();
    expect(duplicateAccountNumberWarning(a, [a, { ...b, owner: a.owner }])).toBeUndefined();
  });
});
