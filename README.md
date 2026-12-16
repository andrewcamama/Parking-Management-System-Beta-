# Parking Management System

A simple web-based Parking Management System built with **MySQL**, **Node.js (Express)**, and **HTML/CSS/JavaScript**. All business rules live inside MySQL stored procedures, functions, and triggers.

## Requirements

- **Node.js** (v18 or higher)
- **MySQL** (v8.0 or higher)

## Setup Steps
### Using XAMPP / phpMyAdmin?
1. Start **MySQL** in the XAMPP Control Panel.
2. Open `http://localhost/phpmyadmin` > **Import** > choose `parking_system.sql`.
3. If you see a "Commands out of sync" error, uncheck **"Enable foreign key checks"** on the Import page and import again.
4. Or run in the terminal: `cmd /c "C:\xampp\mysql\bin\mysql.exe -u root < parking_system.sql"`

> The test `CALL`s below are meant to be run **once** after a fresh import. Re-import the script to reset the data.

## Sample Data (for the demo)
| Plate | Type | Notes |
|---|---|---|
| ABC-1234 | Car | Subscriber (Active), currently parked at A1 |
| NON-4444 | Car | Walk-in, currently parked at A2 |
| XYZ-5678 | Motorcycle | Subscriber (Active) |
| VAN-9012 | Van | Subscription expired |

Rates per hour: Motorcycle 20, Car 40, Van 60 (1-hour minimum, rounded up, free for active subscribers).

## Pages
Dashboard, Entry, Slots, Exit, Customers (add Subscriptions here if you made that page).

## Troubleshooting
| Error | Fix |
|---|---|
| `Parking database not found` | Import `parking_system.sql` first |
| `ECONNREFUSED` | Start MySQL |
| `Access denied for user` | Check `DB_USER` and `DB_PASSWORD` in `.env` |
| `EADDRINUSE` | Change `PORT` in `.env` |



1. **Import the database script**
   Open `parking_system.sql` in MySQL Workbench (or run `mysql -u root -p < parking_system.sql`) to create `parking_db`, tables, procedures, functions, triggers, and sample data.

2. **Create `.env`**
   Copy `.env.example` to `.env` and fill in your MySQL login info:
   ```bash
   cp .env.example .env
   ```

3. **Install dependencies**
   ```bash
   npm install
   ```

4. **Start the server**
   ```bash
   npm start
   ```

5. **Open the app**
   Go to `http://localhost:3000` in your browser.

## MySQL Logic Overview

### Stored Procedures
- `sp_get_dashboard_summary()` — returns slot counts, active vehicles, revenue, and recent activity logs.
- `sp_AssignParkingSlot(p_vehicle_type, p_slot_id, OUT o_slot_id)` — auto-assigns or validates an available parking slot.
- `sp_RegisterVehicleEntry(p_plate, p_vehicle_type, p_slot_id)` — records vehicle entry and blocks duplicate active entries.
- `sp_get_slots(p_status)` — lists parking slots and currently parked vehicles.
- `sp_update_slot_status(p_slot_id, p_status)` — sets an empty slot to `Available` or `Maintenance`.
- `sp_get_active_tickets()` — lists parked vehicles with live estimated hours and fees.
- `sp_ProcessVehicleExit(p_plate)` — calculates final fee, completes the ticket, and returns the receipt.
- `sp_get_customers()` — lists customers with their latest subscription and computed status.
- `sp_RegisterSubscription(p_full_name, p_phone, p_plate, p_vehicle_type, p_plan_name)` — registers a customer/subscription and blocks overlapping active plans.
- `sp_update_subscription_status(p_subscription_id, p_action)` — renews or cancels a subscription.
- `sp_UpdateCustomer(p_customer_id, p_full_name, p_phone)` — updates a customer's name and phone number.

### Functions
- `fn_CheckSubscriptionStatus(p_plate)` — returns `'Active'`, `'Expired'`, or `'None'` based on the latest subscription dates and status.
- `fn_CalculateParkingFee(p_vehicle_type, p_entry_time, p_exit_time, p_is_subscriber)` — reads hourly rates from the `rates` table (1-hour minimum, rounded up; `0.00` for subscribers).

### Triggers
- `trg_after_ticket_insert` — marks the assigned slot `Occupied` and writes an `ENTRY` log.
- `trg_after_ticket_update` — marks the slot `Available` and writes an `EXIT` log on checkout.
- `trg_before_subscription_insert` — sets status to `Expired` if a subscription is inserted with a past `end_date`.

## 5 Test `CALL` Statements (MySQL Workbench)

Run these after importing `parking_system.sql`:

```sql
-- 1. Register a new customer and subscription
CALL sp_RegisterSubscription('Ana Reyes', '09175551234', 'DEF-5678', 'Car', 'Monthly');

-- 2. Park the new vehicle (auto-assigns an available Car slot)
CALL sp_RegisterVehicleEntry('DEF-5678', 'Car', NULL);

-- 3. View all slots and see the newly occupied slot
CALL sp_get_slots('ALL');

-- 4. Exit the vehicle and verify the free subscriber receipt
CALL sp_ProcessVehicleExit('DEF-5678');

-- 5. Update a customer's name and phone number
CALL sp_UpdateCustomer(1, 'Juan M. Dela Cruz', '09170001111');
```
