const express = require("express");
const { Pool } = require("pg");
const Redis = require("ioredis");

const app = express();

const pool = new Pool({
  host: process.env.DB_HOST,
  user: "postgres",
  password: "postgres",
  database: "postgres",
  port: 5432,
  connectionTimeoutMillis: 5000,
  query_timeout: 5000,
});

const redis = new Redis({
  host: process.env.REDIS_HOST,
  port: 6379,
  connectTimeout: 5000,
  maxRetriesPerRequest: 1,
});

pool.on("error", (err) => console.error("Unexpected PostgreSQL pool error", err));
redis.on("error", (err) => console.error("Redis connection error", err));

async function checkDependencies() {
  await Promise.all([pool.query("SELECT 1"), redis.ping()]);
}

app.get("/api/users", async (req, res) => {
  try {
    const result = await pool.query("SELECT NOW()");
    await redis.set("last_call", Date.now());
    res.json({ ok: true, time: result.rows[0] });
  } catch (err) {
    console.error("GET /api/users failed", err);
    res.status(503).json({ ok: false, error: "A dependency is unavailable" });
  }
});

app.get("/status", async (req, res) => {
  try {
    await checkDependencies();
    res.json({ status: "ok" });
  } catch (err) {
    console.error("Readiness check failed", err.message);
    res.status(503).json({ status: "unavailable" });
  }
});

app.listen(3000, () => console.log("API running on 3000"));
