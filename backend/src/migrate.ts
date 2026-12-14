import pg from "pg";
import { readConfig } from "./config.js";
import { migrate } from "./database.js";

const config = readConfig(process.env);
const pool = new pg.Pool({
  connectionString: config.databaseUrl,
  connectionTimeoutMillis: 5000,
});
try {
  await migrate(pool);
} finally {
  await pool.end();
}
