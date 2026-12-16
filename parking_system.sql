-- ============================================================
-- PARKING MANAGEMENT SYSTEM - STAGE 1 (MySQL Database Script)
-- ============================================================

DROP DATABASE IF EXISTS parking_db;
CREATE DATABASE parking_db;
USE parking_db;

-- ------------------------------------------------------------
-- 1. TABLES
-- ------------------------------------------------------------

CREATE TABLE customers (
    customer_id INT AUTO_INCREMENT PRIMARY KEY,
    full_name VARCHAR(100) NOT NULL,
    phone VARCHAR(20) NOT NULL,
    plate_number VARCHAR(20) NOT NULL UNIQUE,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL DEFAULT 'Car',
    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE subscriptions (
    subscription_id INT AUTO_INCREMENT PRIMARY KEY,
    customer_id INT NOT NULL,
    plan_name ENUM('Monthly', 'Quarterly', 'Annual') NOT NULL DEFAULT 'Monthly',
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    monthly_fee DECIMAL(10, 2) NOT NULL,
    status ENUM('Active', 'Expired', 'Cancelled') NOT NULL DEFAULT 'Active',
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id) ON DELETE CASCADE
);

CREATE TABLE parking_slots (
    slot_id INT AUTO_INCREMENT PRIMARY KEY,
    slot_code VARCHAR(10) NOT NULL UNIQUE,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL DEFAULT 'Car',
    floor_level VARCHAR(20) NOT NULL DEFAULT 'Floor 1',
    status ENUM('Available', 'Occupied', 'Maintenance') NOT NULL DEFAULT 'Available'
);

CREATE TABLE parking_tickets (
    ticket_id INT AUTO_INCREMENT PRIMARY KEY,
    plate_number VARCHAR(20) NOT NULL,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL,
    slot_id INT NOT NULL,
    customer_id INT NULL,
    entry_time DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    exit_time DATETIME NULL,
    total_hours INT NULL,
    fee_amount DECIMAL(10, 2) NOT NULL DEFAULT 0.00,
    ticket_status ENUM('Parked', 'Completed') NOT NULL DEFAULT 'Parked',
    FOREIGN KEY (slot_id) REFERENCES parking_slots(slot_id),
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id) ON DELETE SET NULL
);

CREATE TABLE activity_logs (
    log_id INT AUTO_INCREMENT PRIMARY KEY,
    action_type VARCHAR(30) NOT NULL,
    description VARCHAR(255) NOT NULL,
    logged_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- ------------------------------------------------------------
-- 2. FUNCTIONS (Fee calculation & subscription check)
-- ------------------------------------------------------------

DELIMITER //

-- Returns 1 if plate has an active subscription today, otherwise 0
CREATE FUNCTION fn_has_active_subscription(p_plate VARCHAR(20))
RETURNS TINYINT
DETERMINISTIC
READS SQL DATA
BEGIN
    DECLARE v_active TINYINT DEFAULT 0;

    SELECT 1 INTO v_active
    FROM customers c
    INNER JOIN subscriptions s ON c.customer_id = s.customer_id
    WHERE c.plate_number = UPPER(TRIM(p_plate))
      AND s.status = 'Active'
      AND CURDATE() BETWEEN s.start_date AND s.end_date
    LIMIT 1;

    RETURN IFNULL(v_active, 0);
END //

-- Calculates parking fee based on vehicle type, duration, and subscription
-- Rates: Motorcycle = 20/hr, Car = 40/hr, Van = 60/hr (minimum 1 hour; free for subscribers)
CREATE FUNCTION fn_calculate_parking_fee(
    p_vehicle_type VARCHAR(20),
    p_entry_time DATETIME,
    p_exit_time DATETIME,
    p_is_subscriber TINYINT
)
RETURNS DECIMAL(10, 2)
DETERMINISTIC
NO SQL
BEGIN
    DECLARE v_hours INT;
    DECLARE v_rate DECIMAL(10, 2);

    IF p_is_subscriber = 1 THEN
        RETURN 0.00;
    END IF;

    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, p_entry_time, p_exit_time) / 60));

    CASE p_vehicle_type
        WHEN 'Motorcycle' THEN SET v_rate = 20.00;
        WHEN 'Van' THEN SET v_rate = 60.00;
        ELSE SET v_rate = 40.00;
    END CASE;

    RETURN v_hours * v_rate;
END //

-- ------------------------------------------------------------
-- 3. TRIGGERS (Automatic slot status updates & audit logs)
-- ------------------------------------------------------------

-- Mark slot as Occupied and record log when a vehicle enters
CREATE TRIGGER trg_after_ticket_insert
AFTER INSERT ON parking_tickets
FOR EACH ROW
BEGIN
    UPDATE parking_slots
    SET status = 'Occupied'
    WHERE slot_id = NEW.slot_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES (
        'ENTRY',
        CONCAT(NEW.vehicle_type, ' (', NEW.plate_number, ') parked at slot ID ', NEW.slot_id)
    );
END //

-- Mark slot as Available and record log when a vehicle exits
CREATE TRIGGER trg_after_ticket_update
AFTER UPDATE ON parking_tickets
FOR EACH ROW
BEGIN
    IF OLD.ticket_status = 'Parked' AND NEW.ticket_status = 'Completed' THEN
        UPDATE parking_slots
        SET status = 'Available'
        WHERE slot_id = NEW.slot_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES (
            'EXIT',
            CONCAT(NEW.plate_number, ' exited from slot ID ', NEW.slot_id, ' | Fee: ', FORMAT(NEW.fee_amount, 2))
        );
    END IF;
END //

-- Set subscription status automatically on insert based on end_date
CREATE TRIGGER trg_before_subscription_insert
BEFORE INSERT ON subscriptions
FOR EACH ROW
BEGIN
    IF NEW.status <> 'Cancelled' AND NEW.end_date < CURDATE() THEN
        SET NEW.status = 'Expired';
    END IF;
END //

-- ------------------------------------------------------------
-- 4. STORED PROCEDURES (All business logic lives here)
-- ------------------------------------------------------------

-- 4.1 Dashboard summary metrics + recent activity logs
CREATE PROCEDURE sp_get_dashboard_summary()
BEGIN
    SELECT
        COUNT(*) AS total_slots,
        SUM(CASE WHEN status = 'Available' THEN 1 ELSE 0 END) AS available_slots,
        SUM(CASE WHEN status = 'Occupied' THEN 1 ELSE 0 END) AS occupied_slots,
        SUM(CASE WHEN status = 'Maintenance' THEN 1 ELSE 0 END) AS maintenance_slots,
        (SELECT COUNT(*) FROM parking_tickets WHERE ticket_status = 'Parked') AS active_parked,
        (SELECT COUNT(*) FROM subscriptions WHERE status = 'Active' AND CURDATE() BETWEEN start_date AND end_date) AS active_subscribers,
        IFNULL((SELECT SUM(fee_amount) FROM parking_tickets WHERE ticket_status = 'Completed' AND DATE(exit_time) = CURDATE()), 0.00) AS today_revenue,
        IFNULL((SELECT SUM(fee_amount) FROM parking_tickets WHERE ticket_status = 'Completed'), 0.00) AS total_revenue
    FROM parking_slots;

    SELECT log_id, action_type, description, logged_at
    FROM activity_logs
    ORDER BY log_id DESC
    LIMIT 10;
END //

-- 4.2 Vehicle Entry (pass p_slot_id = NULL or 0 to auto-assign first available slot)
CREATE PROCEDURE sp_vehicle_entry(
    IN p_plate VARCHAR(20),
    IN p_vehicle_type VARCHAR(20),
    IN p_slot_id INT
)
BEGIN
    DECLARE v_plate VARCHAR(20);
    DECLARE v_already_parked INT DEFAULT 0;
    DECLARE v_slot_id INT DEFAULT NULL;
    DECLARE v_slot_status VARCHAR(20) DEFAULT NULL;
    DECLARE v_slot_vtype VARCHAR(20) DEFAULT NULL;
    DECLARE v_customer_id INT DEFAULT NULL;

    SET v_plate = UPPER(TRIM(p_plate));

    IF v_plate IS NULL OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Plate number is required.';
    END IF;

    IF p_vehicle_type NOT IN ('Car', 'Motorcycle', 'Van') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid vehicle type.';
    END IF;

    -- Prevent duplicate active entry for the same plate
    SELECT COUNT(*) INTO v_already_parked
    FROM parking_tickets
    WHERE plate_number = v_plate AND ticket_status = 'Parked';

    IF v_already_parked > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This vehicle is already parked inside.';
    END IF;

    -- Auto-assign slot or validate chosen slot
    IF p_slot_id IS NULL OR p_slot_id = 0 THEN
        SET v_slot_id = (
            SELECT slot_id
            FROM parking_slots
            WHERE status = 'Available' AND vehicle_type = p_vehicle_type
            ORDER BY slot_id
            LIMIT 1
        );

        IF v_slot_id IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No available slots for this vehicle type.';
        END IF;
    ELSE
        SET v_slot_status = (SELECT status FROM parking_slots WHERE slot_id = p_slot_id);
        SET v_slot_vtype = (SELECT vehicle_type FROM parking_slots WHERE slot_id = p_slot_id);

        IF v_slot_status IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot does not exist.';
        END IF;

        IF v_slot_status <> 'Available' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot is not available.';
        END IF;

        IF v_slot_vtype <> p_vehicle_type THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot does not match the vehicle type.';
        END IF;

        SET v_slot_id = p_slot_id;
    END IF;

    -- Link customer if plate belongs to a registered customer
    SET v_customer_id = (
        SELECT customer_id
        FROM customers
        WHERE plate_number = v_plate
        LIMIT 1
    );

    INSERT INTO parking_tickets (plate_number, vehicle_type, slot_id, customer_id)
    VALUES (v_plate, p_vehicle_type, v_slot_id, v_customer_id);

    -- Return created ticket details
    SELECT
        t.ticket_id,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        s.floor_level,
        t.entry_time,
        fn_has_active_subscription(t.plate_number) AS is_subscriber
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    WHERE t.ticket_id = LAST_INSERT_ID();
END //

-- 4.3 Slot Monitoring (pass NULL or 'ALL' to see all slots)
CREATE PROCEDURE sp_get_slots(IN p_status VARCHAR(20))
BEGIN
    SELECT
        s.slot_id,
        s.slot_code,
        s.vehicle_type,
        s.floor_level,
        s.status,
        t.ticket_id,
        t.plate_number,
        t.entry_time,
        fn_has_active_subscription(t.plate_number) AS is_subscriber
    FROM parking_slots s
    LEFT JOIN parking_tickets t
        ON s.slot_id = t.slot_id AND t.ticket_status = 'Parked'
    WHERE p_status IS NULL OR p_status = '' OR p_status = 'ALL' OR s.status = p_status
    ORDER BY s.slot_code;
END //

-- 4.4 Update Slot Status (toggle between Available and Maintenance)
CREATE PROCEDURE sp_update_slot_status(
    IN p_slot_id INT,
    IN p_status VARCHAR(20)
)
BEGIN
    DECLARE v_current_status VARCHAR(20) DEFAULT NULL;

    SET v_current_status = (SELECT status FROM parking_slots WHERE slot_id = p_slot_id);

    IF v_current_status IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Slot not found.';
    END IF;

    IF v_current_status = 'Occupied' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot change status of an occupied slot.';
    END IF;

    IF p_status NOT IN ('Available', 'Maintenance') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Status must be Available or Maintenance.';
    END IF;

    UPDATE parking_slots
    SET status = p_status
    WHERE slot_id = p_slot_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES ('SLOT', CONCAT('Slot ID ', p_slot_id, ' set to ', p_status));

    SELECT * FROM parking_slots WHERE slot_id = p_slot_id;
END //

-- 4.5 List currently parked vehicles with live estimated fee (for Vehicle Exit page)
CREATE PROCEDURE sp_get_active_tickets()
BEGIN
    SELECT
        t.ticket_id,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        s.floor_level,
        t.entry_time,
        GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, t.entry_time, NOW()) / 60)) AS estimated_hours,
        fn_has_active_subscription(t.plate_number) AS is_subscriber,
        fn_calculate_parking_fee(
            t.vehicle_type,
            t.entry_time,
            NOW(),
            fn_has_active_subscription(t.plate_number)
        ) AS estimated_fee
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    WHERE t.ticket_status = 'Parked'
    ORDER BY t.entry_time DESC;
END //

-- 4.6 Vehicle Exit (compute fee, complete ticket, trigger frees slot)
CREATE PROCEDURE sp_vehicle_exit(IN p_plate VARCHAR(20))
BEGIN
    DECLARE v_plate VARCHAR(20);
    DECLARE v_ticket_id INT DEFAULT NULL;
    DECLARE v_vehicle_type VARCHAR(20);
    DECLARE v_entry_time DATETIME;
    DECLARE v_exit_time DATETIME;
    DECLARE v_is_sub TINYINT;
    DECLARE v_hours INT;
    DECLARE v_fee DECIMAL(10, 2);

    SET v_plate = UPPER(TRIM(p_plate));

    IF v_plate IS NULL OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Plate number is required.';
    END IF;

    SET v_ticket_id = (
        SELECT ticket_id
        FROM parking_tickets
        WHERE plate_number = v_plate AND ticket_status = 'Parked'
        LIMIT 1
    );

    IF v_ticket_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No active parking ticket found for this plate.';
    END IF;

    SELECT vehicle_type, entry_time
    INTO v_vehicle_type, v_entry_time
    FROM parking_tickets
    WHERE ticket_id = v_ticket_id;

    SET v_exit_time = NOW();
    SET v_is_sub = fn_has_active_subscription(v_plate);
    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, v_entry_time, v_exit_time) / 60));
    SET v_fee = fn_calculate_parking_fee(v_vehicle_type, v_entry_time, v_exit_time, v_is_sub);

    UPDATE parking_tickets
    SET exit_time = v_exit_time,
        total_hours = v_hours,
        fee_amount = v_fee,
        ticket_status = 'Completed'
    WHERE ticket_id = v_ticket_id;

    -- Return exit receipt
    SELECT
        t.ticket_id,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        t.entry_time,
        t.exit_time,
        t.total_hours,
        t.fee_amount,
        v_is_sub AS is_subscriber
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    WHERE t.ticket_id = v_ticket_id;
END //

-- 4.7 List Customers and their Subscriptions
CREATE PROCEDURE sp_get_customers()
BEGIN
    SELECT
        c.customer_id,
        c.full_name,
        c.phone,
        c.plate_number,
        c.vehicle_type,
        s.subscription_id,
        s.plan_name,
        s.start_date,
        s.end_date,
        s.monthly_fee,
        s.status
    FROM customers c
    LEFT JOIN subscriptions s ON c.customer_id = s.customer_id
    ORDER BY c.customer_id DESC;
END //

-- 4.8 Add a new Customer + Subscription
CREATE PROCEDURE sp_add_customer_subscription(
    IN p_full_name VARCHAR(100),
    IN p_phone VARCHAR(20),
    IN p_plate VARCHAR(20),
    IN p_vehicle_type VARCHAR(20),
    IN p_plan_name VARCHAR(20)
)
BEGIN
    DECLARE v_plate VARCHAR(20);
    DECLARE v_exists INT DEFAULT 0;
    DECLARE v_customer_id INT;
    DECLARE v_months INT DEFAULT 1;
    DECLARE v_fee DECIMAL(10, 2) DEFAULT 1500.00;

    SET v_plate = UPPER(TRIM(p_plate));

    IF TRIM(p_full_name) = '' OR TRIM(p_phone) = '' OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Name, phone, and plate number are required.';
    END IF;

    SELECT COUNT(*) INTO v_exists
    FROM customers
    WHERE plate_number = v_plate;

    IF v_exists > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A customer with this plate number already exists.';
    END IF;

    CASE p_plan_name
        WHEN 'Quarterly' THEN
            SET v_months = 3;
            SET v_fee = 4000.00;
        WHEN 'Annual' THEN
            SET v_months = 12;
            SET v_fee = 15000.00;
        ELSE
            SET p_plan_name = 'Monthly';
            SET v_months = 1;
            SET v_fee = 1500.00;
    END CASE;

    INSERT INTO customers (full_name, phone, plate_number, vehicle_type)
    VALUES (TRIM(p_full_name), TRIM(p_phone), v_plate, p_vehicle_type);

    SET v_customer_id = LAST_INSERT_ID();

    INSERT INTO subscriptions (customer_id, plan_name, start_date, end_date, monthly_fee, status)
    VALUES (
        v_customer_id,
        p_plan_name,
        CURDATE(),
        DATE_ADD(CURDATE(), INTERVAL v_months MONTH),
        v_fee,
        'Active'
    );

    INSERT INTO activity_logs (action_type, description)
    VALUES ('SUBSCRIPTION', CONCAT('New ', p_plan_name, ' plan for ', v_plate));

    SELECT
        c.customer_id,
        c.full_name,
        c.phone,
        c.plate_number,
        c.vehicle_type,
        s.subscription_id,
        s.plan_name,
        s.start_date,
        s.end_date,
        s.monthly_fee,
        s.status
    FROM customers c
    INNER JOIN subscriptions s ON c.customer_id = s.customer_id
    WHERE c.customer_id = v_customer_id;
END //

-- 4.9 Renew or Cancel a Subscription
CREATE PROCEDURE sp_update_subscription_status(
    IN p_subscription_id INT,
    IN p_action VARCHAR(20)
)
BEGIN
    DECLARE v_plan VARCHAR(20) DEFAULT NULL;
    DECLARE v_end DATE;
    DECLARE v_months INT DEFAULT 1;

    SELECT plan_name, end_date
    INTO v_plan, v_end
    FROM subscriptions
    WHERE subscription_id = p_subscription_id;

    IF v_plan IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Subscription not found.';
    END IF;

    IF p_action = 'Renew' THEN
        CASE v_plan
            WHEN 'Quarterly' THEN SET v_months = 3;
            WHEN 'Annual' THEN SET v_months = 12;
            ELSE SET v_months = 1;
        END CASE;

        UPDATE subscriptions
        SET start_date = CURDATE(),
            end_date = DATE_ADD(GREATEST(CURDATE(), v_end), INTERVAL v_months MONTH),
            status = 'Active'
        WHERE subscription_id = p_subscription_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES ('SUBSCRIPTION', CONCAT('Renewed subscription ID ', p_subscription_id));
    ELSEIF p_action = 'Cancel' THEN
        UPDATE subscriptions
        SET status = 'Cancelled'
        WHERE subscription_id = p_subscription_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES ('SUBSCRIPTION', CONCAT('Cancelled subscription ID ', p_subscription_id));
    ELSE
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Action must be Renew or Cancel.';
    END IF;

    SELECT * FROM subscriptions WHERE subscription_id = p_subscription_id;
END //

DELIMITER ;

-- ------------------------------------------------------------
-- 5. SAMPLE DATA
-- ------------------------------------------------------------

INSERT INTO parking_slots (slot_code, vehicle_type, floor_level, status) VALUES
('A1', 'Car', 'Floor 1', 'Available'),
('A2', 'Car', 'Floor 1', 'Available'),
('A3', 'Car', 'Floor 1', 'Available'),
('A4', 'Car', 'Floor 1', 'Available'),
('A5', 'Car', 'Floor 1', 'Maintenance'),
('M1', 'Motorcycle', 'Floor 1', 'Available'),
('M2', 'Motorcycle', 'Floor 1', 'Available'),
('M3', 'Motorcycle', 'Floor 1', 'Available'),
('V1', 'Van', 'Floor 2', 'Available'),
('V2', 'Van', 'Floor 2', 'Available');

INSERT INTO customers (full_name, phone, plate_number, vehicle_type) VALUES
('Juan Dela Cruz', '09171234567', 'ABC-1234', 'Car'),
('Maria Santos', '09182345678', 'XYZ-5678', 'Motorcycle'),
('Pedro Reyes', '09193456789', 'VAN-9012', 'Van');

INSERT INTO subscriptions (customer_id, plan_name, start_date, end_date, monthly_fee, status) VALUES
(1, 'Monthly', DATE_SUB(CURDATE(), INTERVAL 10 DAY), DATE_ADD(CURDATE(), INTERVAL 20 DAY), 1500.00, 'Active'),
(2, 'Quarterly', DATE_SUB(CURDATE(), INTERVAL 5 DAY), DATE_ADD(CURDATE(), INTERVAL 85 DAY), 4000.00, 'Active'),
(3, 'Monthly', DATE_SUB(CURDATE(), INTERVAL 40 DAY), DATE_SUB(CURDATE(), INTERVAL 10 DAY), 1500.00, 'Active');

-- Sample vehicle entries using stored procedure
CALL sp_vehicle_entry('ABC-1234', 'Car', 1);       -- Subscriber car parked at A1
CALL sp_vehicle_entry('NON-4444', 'Car', NULL);    -- Walk-in car auto-assigned to A2
CALL sp_vehicle_entry('MOTO-777', 'Motorcycle', 6); -- Walk-in motorcycle parked at M1

-- Simulate one completed exit from 3 hours ago so revenue is non-zero
UPDATE parking_tickets
SET entry_time = DATE_SUB(NOW(), INTERVAL 3 HOUR)
WHERE plate_number = 'MOTO-777' AND ticket_status = 'Parked';

CALL sp_vehicle_exit('MOTO-777');

-- ------------------------------------------------------------
-- 6. TEST QUERIES (Run to verify Stage 1)
-- ------------------------------------------------------------

-- Check dashboard counts and activity logs
CALL sp_get_dashboard_summary();

-- Check all slots and who is parked in them
CALL sp_get_slots('ALL');

-- Check currently parked vehicles and their live estimated fees
CALL sp_get_active_tickets();

-- Check customers and subscriptions (Pedro's should automatically show 'Expired')
CALL sp_get_customers();

-- Test functions directly
SELECT fn_has_active_subscription('ABC-1234') AS subscriber_check;
SELECT fn_calculate_parking_fee('Car', DATE_SUB(NOW(), INTERVAL 3 HOUR), NOW(), 0) AS walkin_car_3hrs_fee;
