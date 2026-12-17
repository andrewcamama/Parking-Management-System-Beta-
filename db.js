import mysql from 'mysql2/promise';
import dotenv from 'dotenv';

dotenv.config();

// Create a reusable MySQL connection pool
const pool = mysql.createPool({
  host: process.env.DB_HOST || 'localhost',
  user: process.env.DB_USER || 'root',
  password: process.env.DB_PASSWORD || '',
  database: process.env.DB_NAME || 'parking_db',
  charset: 'utf8mb4_unicode_ci',
  waitForConnections: true,
  connectionLimit: 10
});

export default pool;
