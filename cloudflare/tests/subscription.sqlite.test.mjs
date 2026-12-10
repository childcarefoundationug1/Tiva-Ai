import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { randomUUID } from "node:crypto";

const workerSource = fs.readFileSync(
  path.join(process.cwd(), "cloudflare/worker.js"),
  "utf8"
);

const startMarker = "async function activateVerifiedSubscription(";
const endMarker = "\nasync function verifySubscriptionPayment(";

const start = workerSource.indexOf(startMarker);
const end = workerSource.indexOf(endMarker, start);

if (start < 0 || end < 0 || end <= start) {
  throw new Error(
    "Could not safely extract the production subscription activation helper."
  );
}

const helperSource =
  workerSource.slice(start, end) +
  "\nexport { activateVerifiedSubscription };";

const helperUrl =
  "data:text/javascript;base64," +
  Buffer.from(helperSource).toString("base64");

const { activateVerifiedSubscription } = await import(helperUrl);

const migration = fs.readFileSync(
  path.join(
    process.cwd(),
    "cloudflare/migrations/0001_tiva_subscriptions.sql"
  ),
  "utf8"
);

const uid = "tiva-sqlite-regression-user";

function createDatabase(dbPath) {
  const db = new DatabaseSync(dbPath);
  db.exec("PRAGMA busy_timeout = 15000");
  db.exec("PRAGMA foreign_keys = ON");

  return db;
}

function createD1Adapter(db) {
  return {
    prepare(sql) {
      let values = [];

      return {
        bind(...args) {
          values = args;
          return this;
        },

        async run() {
          const result = db.prepare(sql).run(...values);

          return {
            meta: {
              changes: Number(result.changes)
            }
          };
        },

        async first() {
          return db.prepare(sql).get(...values) ?? null;
        }
      };
    },

    async batch(statements) {
      db.exec("BEGIN IMMEDIATE");

      try {
        const results = [];

        for (const statement of statements) {
          results.push(
            db.prepare(statement.sql).run(...statement.values)
          );
        }

        db.exec("COMMIT");

        return results.map(result => ({
          meta: {
            changes: Number(result.changes)
          }
        }));
      } catch (error) {
        try {
          db.exec("ROLLBACK");
        } catch {}

        throw error;
      }
    }
  };
}

function prepareStatement(sql, values) {
  return {
    sql,
    values
  };
}

/*
 * The D1 adapter above retains SQL and bound values.
 * This wrapper makes its batch statements compatible with the adapter.
 */
function createCompatibleD1Adapter(db) {
  return {
    prepare(sql) {
      const statement = prepareStatement(sql, []);

      return {
        sql,

        get values() {
          return statement.values;
        },

        bind(...values) {
          statement.values = values;
          return this;
        },

        async run() {
          const result = db.prepare(sql).run(...statement.values);

          return {
            meta: {
              changes: Number(result.changes)
            }
          };
        },

        async first() {
          return db.prepare(sql).get(...statement.values) ?? null;
        }
      };
    },

    async batch(statements) {
      db.exec("BEGIN IMMEDIATE");

      try {
        const results = statements.map(statement =>
          db.prepare(statement.sql).run(...statement.values)
        );

        db.exec("COMMIT");

        return results.map(result => ({
          meta: {
            changes: Number(result.changes)
          }
        }));
      } catch (error) {
        try {
          db.exec("ROLLBACK");
        } catch {}

        throw error;
      }
    }
  };
}

function insertPayment(db, {
  paymentId = randomUUID(),
  planCode = "pro_monthly",
  amount = 10000,
  firebaseUid = uid
} = {}) {
  const now = new Date().toISOString();

  db.prepare(`
    INSERT INTO tiva_subscription_payments (
      payment_id,
      firebase_uid,
      client_request_id,
      plan_code,
      amount_ugx,
      currency,
      phone_number,
      provider,
      api_ref,
      state,
      verified_at,
      created_at,
      updated_at
    ) VALUES (
      ?, ?, ?, ?, ?, 'UGX',
      '256771234567', 'MTN', ?,
      'COMPLETE', ?, ?, ?
    )
  `).run(
    paymentId,
    firebaseUid,
    "request-" + paymentId,
    planCode,
    amount,
    "tiva-" + paymentId,
    now,
    now,
    now
  );

  return {
    payment_id: paymentId,
    firebase_uid: firebaseUid,
    plan_code: planCode,
    amount_ugx: amount,
    state: "COMPLETE",
    verified_at: now
  };
}

function createTestDatabase(dbPath) {
  const db = createDatabase(dbPath);
  db.exec(migration);
  return db;
}

function activeSubscriptions(db) {
  return db.prepare(`
    SELECT *
    FROM tiva_subscriptions
    WHERE firebase_uid = ?
      AND status = 'active'
  `).all(uid);
}

function linkedPayment(db, paymentId) {
  return db.prepare(`
    SELECT subscription_id
    FROM tiva_subscription_payments
    WHERE payment_id = ?
      AND firebase_uid = ?
  `).get(paymentId, uid);
}

function durationDays(subscription) {
  return (
    new Date(subscription.period_end).getTime() -
    new Date(subscription.period_start).getTime()
  ) / 86400000;
}

async function activate(db, payment) {
  return activateVerifiedSubscription(
    { DB: createCompatibleD1Adapter(db) },
    payment,
    uid
  );
}

async function runConcurrentWorkers(dbPath, payment) {
  const workers = [
    new Worker(new URL(import.meta.url), {
      workerData: { dbPath, payment }
    }),
    new Worker(new URL(import.meta.url), {
      workerData: { dbPath, payment }
    })
  ];

  await Promise.all(workers.map(worker =>
    new Promise((resolve, reject) => {
      worker.once("message", message => {
        if (message?.error) {
          reject(new Error(message.error));
        } else {
          resolve(message);
        }
      });

      worker.once("error", reject);

      worker.once("exit", code => {
        if (code !== 0) {
          reject(new Error("SQLite worker exited with code " + code));
        }
      });
    })
  ));
}

if (!isMainThread) {
  try {
    const db = createTestDatabase(workerData.dbPath);

    const result = await activate(
      db,
      workerData.payment
    );

    db.close();

    parentPort.postMessage({
      success: true,
      activated: result.activated
    });
  } catch (error) {
    parentPort.postMessage({
      error: error.message
    });
  }
} else {
  const directory = fs.mkdtempSync(
    path.join(os.tmpdir(), "tiva-subscription-regression-")
  );


  test("Partial unique index permits only one unresolved payment per Firebase user", () => {
    const db = createTestDatabase(
      path.join(directory, "unresolved-payment-index.sqlite")
    );

    try {
      const now = new Date().toISOString();

      const insert = (
        paymentId,
        firebaseUid,
        state = "CREATED",
        verifiedAt = null
      ) => {
        db.prepare(`
          INSERT INTO tiva_subscription_payments (
            payment_id,
            firebase_uid,
            client_request_id,
            plan_code,
            amount_ugx,
            currency,
            phone_number,
            provider,
            api_ref,
            state,
            verified_at,
            created_at,
            updated_at
          ) VALUES (?, ?, ?, 'pro_monthly', 15000, 'UGX',
                    '256771234567', 'MTN', ?, ?, ?, ?, ?)
        `).run(
          paymentId,
          firebaseUid,
          "request-" + paymentId,
          "api-" + paymentId,
          state,
          verifiedAt,
          now,
          now
        );
      };

      insert("payment-index-001", "index-user-one");

      assert.throws(
        () => insert("payment-index-002", "index-user-one"),
        /UNIQUE constraint failed/
      );

      insert("payment-index-003", "index-user-two");

      db.prepare(`
        UPDATE tiva_subscription_payments
        SET state = 'FAILED', verified_at = NULL
        WHERE payment_id = 'payment-index-001'
      `).run();

      assert.throws(
        () => insert("payment-index-004", "index-user-one"),
        /UNIQUE constraint failed/
      );

      db.prepare(`
        UPDATE tiva_subscription_payments
        SET verified_at = ?
        WHERE payment_id = 'payment-index-001'
      `).run(now);

      insert("payment-index-004", "index-user-one");

      db.prepare(`
        UPDATE tiva_subscription_payments
        SET state = 'CANCELED', verified_at = NULL
        WHERE payment_id = 'payment-index-004'
      `).run();

      assert.throws(
        () => insert("payment-index-005", "index-user-one"),
        /UNIQUE constraint failed/
      );

      db.prepare(`
        UPDATE tiva_subscription_payments
        SET verified_at = ?
        WHERE payment_id = 'payment-index-004'
      `).run(now);

      insert("payment-index-005", "index-user-one");

      assert.equal(
        db.prepare(`
          SELECT COUNT(*) AS count
          FROM tiva_subscription_payments
          WHERE firebase_uid = 'index-user-one'
        `).get().count,
        3
      );
    } finally {
      db.close();
    }
  });


  test("Production helper activates a monthly subscription for 30 days", async () => {
    const db = createTestDatabase(
      path.join(directory, "monthly.sqlite")
    );

    try {
      const payment = insertPayment(db);

      const result = await activate(db, payment);

      assert.equal(result.activated, true);
      assert.equal(activeSubscriptions(db).length, 1);
      assert.ok(
        durationDays(result.subscription) > 29.99 &&
        durationDays(result.subscription) < 30.01
      );
      assert.ok(linkedPayment(db, payment.payment_id).subscription_id);
    } finally {
      db.close();
    }
  });

  test("Production helper activates an annual subscription for 365 days", async () => {
    const db = createTestDatabase(
      path.join(directory, "annual.sqlite")
    );

    try {
      const payment = insertPayment(db, {
        planCode: "pro_annual",
        amount: 100000
      });

      const result = await activate(db, payment);

      assert.equal(result.activated, true);
      assert.equal(activeSubscriptions(db).length, 1);

      const days = durationDays(result.subscription);

      assert.ok(days > 364.99 && days < 365.01);
    } finally {
      db.close();
    }
  });

  test("Repeating activation for the same payment does not extend twice", async () => {
    const db = createTestDatabase(
      path.join(directory, "duplicate.sqlite")
    );

    try {
      const payment = insertPayment(db);

      const first = await activate(db, payment);
      const firstEnd = first.subscription.period_end;

      const second = await activate(db, payment);

      assert.equal(second.activated, true);
      assert.equal(second.subscription.period_end, firstEnd);
      assert.equal(activeSubscriptions(db).length, 1);
    } finally {
      db.close();
    }
  });

  test("Two different monthly payments extend one active subscription", async () => {
    const db = createTestDatabase(
      path.join(directory, "monthly-renewal.sqlite")
    );

    try {
      const firstPayment = insertPayment(db);
      const secondPayment = insertPayment(db);

      await activate(db, firstPayment);

      const second = await activate(db, secondPayment);

      assert.equal(second.activated, true);
      assert.equal(activeSubscriptions(db).length, 1);
      assert.ok(linkedPayment(db, firstPayment.payment_id).subscription_id);
      assert.ok(linkedPayment(db, secondPayment.payment_id).subscription_id);

      const days = durationDays(second.subscription);

      assert.ok(days > 59.99 && days < 60.01);
    } finally {
      db.close();
    }
  });

  test("Two different annual payments extend one active subscription", async () => {
    const db = createTestDatabase(
      path.join(directory, "annual-renewal.sqlite")
    );

    try {
      const firstPayment = insertPayment(db, {
        planCode: "pro_annual",
        amount: 100000
      });

      const secondPayment = insertPayment(db, {
        planCode: "pro_annual",
        amount: 100000
      });

      await activate(db, firstPayment);

      const second = await activate(db, secondPayment);

      assert.equal(second.activated, true);
      assert.equal(activeSubscriptions(db).length, 1);

      const days = durationDays(second.subscription);

      assert.ok(days > 729.99 && days < 730.01);
    } finally {
      db.close();
    }
  });

  test("Unverified payment cannot activate a subscription", async () => {
    const db = createTestDatabase(
      path.join(directory, "unverified.sqlite")
    );

    try {
      const payment = insertPayment(db);
      payment.verified_at = null;

      const result = await activate(db, payment);

      assert.equal(result.activated, false);
      assert.equal(activeSubscriptions(db).length, 0);
    } finally {
      db.close();
    }
  });

  test("Payment belonging to another Firebase user cannot activate", async () => {
    const db = createTestDatabase(
      path.join(directory, "wrong-user.sqlite")
    );

    try {
      const payment = insertPayment(db);

      const result = await activateVerifiedSubscription(
        { DB: createCompatibleD1Adapter(db) },
        payment,
        "different-firebase-user"
      );

      assert.equal(result.activated, false);
      assert.equal(activeSubscriptions(db).length, 0);
    } finally {
      db.close();
    }
  });

  test("Concurrent activation of the same payment cannot extend twice", async () => {
    const dbPath = path.join(directory, "concurrent.sqlite");
    const db = createTestDatabase(dbPath);

    const payment = insertPayment(db);

    db.close();

    await runConcurrentWorkers(dbPath, payment);

    const resultDb = createDatabase(dbPath);

    try {
      const subscriptions = activeSubscriptions(resultDb);

      assert.equal(subscriptions.length, 1);

      const days = durationDays(subscriptions[0]);

      assert.ok(
        days > 29.99 && days < 30.01,
        "Concurrent activation produced " + days + " days instead of 30."
      );

      assert.ok(
        linkedPayment(resultDb, payment.payment_id).subscription_id
      );
    } finally {
      resultDb.close();
    }
  });
}
