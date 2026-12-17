import express from 'express';
import dotenv from 'dotenv';
import pool from './db.js';

dotenv.config();

const app = express();
const PORT = process.env.PORT || 3000;

app.use(express.json());
app.use(express.static('public'));

// Get dashboard slot counts, revenue, and recent activity logs
app.get('/api/dashboard', async (req, res) => {
  try {
    const [results] = await pool.query('CALL sp_get_dashboard_summary()');
    res.json({
      success: true,
      data: {
        ...results[0][0],
        recent_logs: results[1]
      }
    });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Get all parking slots with floor area and current status
app.get('/api/slots', async (req, res) => {
  try {
    const status = req.query.status || 'ALL';
    const [results] = await pool.query('CALL sp_get_slots(?)', [status]);
    res.json({ success: true, data: results[0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Update slot status between Available and Maintenance
app.put('/api/slots/:slot_id', async (req, res) => {
  try {
    const { status } = req.body;
    const [results] = await pool.query('CALL sp_update_slot_status(?, ?)', [
      req.params.slot_id,
      status || ''
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Get all parking areas for dropdowns
app.get('/api/areas', async (req, res) => {
  try {
    const [rows] = await pool.query('SELECT area_id, area_name FROM parking_areas ORDER BY area_id');
    res.json({ success: true, data: rows });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Get slot counts per parking area
app.get('/api/areas/summary', async (req, res) => {
  try {
    const [results] = await pool.query('CALL sp_get_area_summary()');
    res.json({ success: true, data: results[0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Register a vehicle entry and assign a parking slot
app.post('/api/entry', async (req, res) => {
  try {
    const { plate_number, vehicle_type, slot_id, area_id } = req.body;
    const [results] = await pool.query('CALL sp_RegisterVehicleEntry(?, ?, ?, ?)', [
      plate_number || '',
      vehicle_type || '',
      slot_id || null,
      area_id || null
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Process a vehicle exit and return duration and fee due
app.post('/api/exit', async (req, res) => {
  try {
    const { plate_number } = req.body;
    const [results] = await pool.query('CALL sp_ProcessVehicleExit(?)', [
      plate_number || ''
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Get all currently parked vehicles with estimated fee
app.get('/api/vehicles', async (req, res) => {
  try {
    const [results] = await pool.query('CALL sp_get_active_tickets()');
    res.json({ success: true, data: results[0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Get all registered customers and their subscription details
app.get('/api/customers', async (req, res) => {
  try {
    const [results] = await pool.query('CALL sp_get_customers()');
    res.json({ success: true, data: results[0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Register a new customer with a subscription plan
app.post('/api/customers', async (req, res) => {
  try {
    const { full_name, phone, plate_number, vehicle_type, plan_name } = req.body;
    const [results] = await pool.query('CALL sp_RegisterSubscription(?, ?, ?, ?, ?)', [
      full_name || '',
      phone || '',
      plate_number || '',
      vehicle_type || 'Car',
      plan_name || 'Monthly'
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Update a customer's name and phone number
app.put('/api/customers/:customer_id', async (req, res) => {
  try {
    const { full_name, phone } = req.body;
    const [results] = await pool.query('CALL sp_UpdateCustomer(?, ?, ?)', [
      req.params.customer_id,
      full_name || '',
      phone || ''
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Renew or cancel an existing subscription
app.put('/api/subscriptions/:subscription_id', async (req, res) => {
  try {
    const { action } = req.body;
    const [results] = await pool.query('CALL sp_update_subscription_status(?, ?)', [
      req.params.subscription_id,
      action || ''
    ]);
    res.json({ success: true, data: results[0][0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

// Check a customer's subscription status using MySQL function
app.get('/api/subscriptions/:customer_id', async (req, res) => {
  try {
    const [rows] = await pool.query(
      `SELECT
        c.customer_id,
        c.full_name,
        c.plate_number,
        IF(fn_CheckSubscriptionStatus(c.plate_number) = 'Active', 1, 0) AS is_active,
        s.subscription_id,
        s.plan_name,
        s.start_date,
        s.end_date,
        fn_CheckSubscriptionStatus(c.plate_number) AS status
      FROM customers c
      LEFT JOIN subscriptions s ON c.customer_id = s.customer_id
      WHERE c.customer_id = ?
      ORDER BY s.subscription_id DESC
      LIMIT 1`,
      [req.params.customer_id]
    );
    if (rows.length === 0) {
      return res.status(404).json({ success: false, message: 'Customer not found.' });
    }
    res.json({ success: true, data: rows[0] });
  } catch (err) {
    res.status(400).json({ success: false, message: err.sqlMessage || err.message });
  }
});

app.listen(PORT, () => {
  console.log(`Server running on http://localhost:${PORT}`);
});
