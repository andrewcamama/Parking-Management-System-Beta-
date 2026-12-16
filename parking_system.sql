-- ============================================================
-- PARKING MANAGEMENT SYSTEM (MySQL Database Script)
-- ============================================================
DROP DATABASE IF EXISTS parking_db;
CREATE DATABASE parking_db CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE parking_db;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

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

CREATE TABLE rates (
    rate_id INT AUTO_INCREMENT PRIMARY KEY,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL UNIQUE,
    rate_per_hour DECIMAL(10, 2) NOT NULL
);

-- Seed hourly parking rates before functions so fn_CalculateParkingFee can read them
INSERT INTO rates (vehicle_type, rate_per_hour) VALUES
('Motorcycle', 20.00),
('Car', 40.00),
('Van', 60.00);

-- ------------------------------------------------------------
-- 2. FUNCTIONS (Subscription status & fee calculation)
-- ------------------------------------------------------------

DELIMITER //

-- Returns 'Active', 'Expired', or 'None' based on latest subscription dates and status
CREATE FUNCTION fn_CheckSubscriptionStatus(p_plate VARCHAR(20))
RETURNS VARCHAR(20)
DETERMINISTIC
READS SQL DATA
BEGIN
    DECLARE v_status VARCHAR(20) DEFAULT NULL;
    DECLARE v_start DATE DEFAULT NULL;
    DECLARE v_end DATE DEFAULT NULL;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_status = NULL;

    IF p_plate IS NULL OR TRIM(p_plate) = '' THEN
        RETURN 'None';
    END IF;

    SELECT s.status, s.start_date, s.end_date
    INTO v_status, v_start, v_end
    FROM customers c
    INNER JOIN subscriptions s ON c.customer_id = s.customer_id
    WHERE c.plate_number = UPPER(TRIM(p_plate))
    ORDER BY s.subscription_id DESC
    LIMIT 1;

    IF v_status IS NULL OR v_status = 'Cancelled' THEN
        RETURN 'None';
    END IF;

    IF v_status = 'Active' AND CURDATE() BETWEEN v_start AND v_end THEN
        RETURN 'Active';
    END IF;

    RETURN 'Expired';
END //

-- Calculates parking fee using rate_per_hour from rates table (defaults to 40.00)
CREATE FUNCTION fn_CalculateParkingFee(
    p_vehicle_type VARCHAR(20),
    p_entry_time DATETIME,
    p_exit_time DATETIME,
    p_is_subscriber TINYINT
)
RETURNS DECIMAL(10, 2)
DETERMINISTIC
READS SQL DATA
BEGIN
    DECLARE v_hours INT;
    DECLARE v_rate DECIMAL(10, 2) DEFAULT 40.00;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_rate = 40.00;

    IF p_is_subscriber = 1 THEN
        RETURN 0.00;
    END IF;

    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, p_entry_time, p_exit_time) / 60));

    SELECT rate_per_hour INTO v_rate
    FROM rates
    WHERE vehicle_type = p_vehicle_type
    LIMIT 1;

    RETURN v_hours * IFNULL(v_rate, 40.00);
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

-- 4.2 Assign or validate a parking slot for a vehicle type
CREATE PROCEDURE sp_AssignParkingSlot(
    IN p_vehicle_type VARCHAR(20),
    IN p_slot_id INT,
    OUT o_slot_id INT
)
BEGIN
    DECLARE v_slot_status VARCHAR(20) DEFAULT NULL;
    DECLARE v_slot_vtype VARCHAR(20) DEFAULT NULL;

    SET o_slot_id = NULL;

    IF p_slot_id IS NULL OR p_slot_id = 0 THEN
        SET o_slot_id = (
            SELECT slot_id
            FROM parking_slots
            WHERE status = 'Available' AND vehicle_type = p_vehicle_type
            ORDER BY slot_id
            LIMIT 1
        );

        IF o_slot_id IS NULL THEN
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

        SET o_slot_id = p_slot_id;
    END IF;
END //

-- 4.3 Vehicle Entry (pass p_slot_id = NULL or 0 to auto-assign first available slot)
CREATE PROCEDURE sp_RegisterVehicleEntry(
    IN p_plate VARCHAR(20),
    IN p_vehicle_type VARCHAR(20),
    IN p_slot_id INT
)
BEGIN
    DECLARE v_plate VARCHAR(20);
    DECLARE v_already_parked INT DEFAULT 0;
    DECLARE v_slot_id INT DEFAULT NULL;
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

    -- Auto-pick or validate the parking slot
    CALL sp_AssignParkingSlot(p_vehicle_type, p_slot_id, v_slot_id);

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
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    WHERE t.ticket_id = LAST_INSERT_ID();
END //

-- 4.4 Slot Monitoring (pass NULL or 'ALL' to see all slots)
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
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber
    FROM parking_slots s
    LEFT JOIN parking_tickets t
        ON s.slot_id = t.slot_id AND t.ticket_status = 'Parked'
    WHERE p_status IS NULL OR p_status = '' OR p_status = 'ALL' OR s.status = p_status
    ORDER BY s.slot_code;
END //

-- 4.5 Update Slot Status (toggle between Available and Maintenance)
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

-- 4.6 List currently parked vehicles with live estimated fee (for Vehicle Exit page)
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
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber,
        fn_CalculateParkingFee(
            t.vehicle_type,
            t.entry_time,
            NOW(),
            IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0)
        ) AS estimated_fee
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    WHERE t.ticket_status = 'Parked'
    ORDER BY t.entry_time DESC;
END //

-- 4.7 Vehicle Exit (compute fee, complete ticket, trigger frees slot)
CREATE PROCEDURE sp_ProcessVehicleExit(IN p_plate VARCHAR(20))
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
    SET v_is_sub = IF(fn_CheckSubscriptionStatus(v_plate) = 'Active', 1, 0);
    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, v_entry_time, v_exit_time) / 60));
    SET v_fee = fn_CalculateParkingFee(v_vehicle_type, v_entry_time, v_exit_time, v_is_sub);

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

-- 4.8 List Customers and their latest Subscription (status computed from dates)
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
        fn_CheckSubscriptionStatus(c.plate_number) AS status
    FROM customers c
    LEFT JOIN subscriptions s
        ON s.subscription_id = (
            SELECT MAX(s2.subscription_id)
            FROM subscriptions s2
            WHERE s2.customer_id = c.customer_id
        )
    ORDER BY c.customer_id DESC;
END //

-- 4.9 Register a Customer + Subscription (rejects overlapping active subscriptions)
CREATE PROCEDURE sp_RegisterSubscription(
    IN p_full_name VARCHAR(100),
    IN p_phone VARCHAR(20),
    IN p_plate VARCHAR(20),
    IN p_vehicle_type VARCHAR(20),
    IN p_plan_name VARCHAR(20)
)
BEGIN
    DECLARE v_plate VARCHAR(20);
    DECLARE v_customer_id INT DEFAULT NULL;
    DECLARE v_months INT DEFAULT 1;
    DECLARE v_fee DECIMAL(10, 2) DEFAULT 1500.00;
    DECLARE v_start DATE;
    DECLARE v_end DATE;
    DECLARE v_overlap_count INT DEFAULT 0;
    DECLARE v_sub_id INT;

    SET v_plate = UPPER(TRIM(p_plate));

    IF TRIM(p_full_name) = '' OR TRIM(p_phone) = '' OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Name, phone, and plate number are required.';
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

    SET v_start = CURDATE();
    SET v_end = DATE_ADD(v_start, INTERVAL v_months MONTH);

    SET v_customer_id = (
        SELECT customer_id
        FROM customers
        WHERE plate_number = v_plate
        LIMIT 1
    );

    IF v_customer_id IS NULL THEN
        INSERT INTO customers (full_name, phone, plate_number, vehicle_type)
        VALUES (TRIM(p_full_name), TRIM(p_phone), v_plate, p_vehicle_type);

        SET v_customer_id = LAST_INSERT_ID();
    ELSE
        -- Reject if customer already has an active subscription overlapping the new period
        SELECT COUNT(*) INTO v_overlap_count
        FROM subscriptions
        WHERE customer_id = v_customer_id
          AND status = 'Active'
          AND start_date <= v_end
          AND end_date >= v_start;

        IF v_overlap_count > 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer already has an active subscription overlapping this period.';
        END IF;
    END IF;

    INSERT INTO subscriptions (customer_id, plan_name, start_date, end_date, monthly_fee, status)
    VALUES (v_customer_id, p_plan_name, v_start, v_end, v_fee, 'Active');

    SET v_sub_id = LAST_INSERT_ID();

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
        fn_CheckSubscriptionStatus(c.plate_number) AS status
    FROM customers c
    INNER JOIN subscriptions s ON s.subscription_id = v_sub_id
    WHERE c.customer_id = v_customer_id;
END //

-- 4.10 Renew or Cancel a Subscription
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

-- 4.11 Update a Customer's name and phone number
CREATE PROCEDURE sp_UpdateCustomer(
    IN p_customer_id INT,
    IN p_full_name VARCHAR(100),
    IN p_phone VARCHAR(20)
)
BEGIN
    DECLARE v_exists INT DEFAULT 0;

    IF p_customer_id IS NULL OR p_customer_id <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Valid customer ID is required.';
    END IF;

    IF TRIM(IFNULL(p_full_name, '')) = '' OR TRIM(IFNULL(p_phone, '')) = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Full name and phone number are required.';
    END IF;

    SELECT COUNT(*) INTO v_exists
    FROM customers
    WHERE customer_id = p_customer_id;

    IF v_exists = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer not found.';
    END IF;

    UPDATE customers
    SET full_name = TRIM(p_full_name),
        phone = TRIM(p_phone)
    WHERE customer_id = p_customer_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES ('CUSTOMER', CONCAT('Updated customer ID ', p_customer_id, ' (', TRIM(p_full_name), ')'));

    SELECT customer_id, full_name, phone, plate_number, vehicle_type, created_at
    FROM customers
    WHERE customer_id = p_customer_id;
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
-- Sample parked vehicles (trigger marks their slots as Occupied)
-- Sample parked vehicles (trigger marks their slots as Occupied)
INSERT INTO parking_tickets (plate_number, vehicle_type, slot_id, customer_id) VALUES
('ABC-1234', 'Car', 1, 1),
('NON-4444', 'Car', 2, NULL),
('MOTO-777', 'Motorcycle', 6, NULL);

-- Simulate one completed exit from 3 hours ago so revenue is non-zero
-- (trigger frees the slot and logs the exit)
UPDATE parking_tickets
SET entry_time = DATE_SUB(NOW(), INTERVAL 3 HOUR),
    exit_time = NOW(),
    total_hours = 3,
    fee_amount = 60.00,
    ticket_status = 'Completed'
WHERE plate_number = 'MOTO-777' AND ticket_status = 'Parked';

-- ------------------------------------------------------------
-- 6. TEST QUERIES (run these one at a time in the SQL tab, not during import)
-- ------------------------------------------------------------
-- CALL sp_get_dashboard_summary();
-- CALL sp_get_slots('ALL');
-- CALL sp_get_active_tickets();
-- CALL sp_get_customers();
-- SELECT fn_CheckSubscriptionStatus('ABC-1234') AS juan_status;
-- SELECT fn_CheckSubscriptionStatus('VAN-9012') AS pedro_status;
-- SELECT fn_CalculateParkingFee('Car', DATE_SUB(NOW(), INTERVAL 3 HOUR), NOW(), 0) AS walkin_car_3hrs_fee;

CALL sp_get_dashboard_summary();
CALL sp_get_slots('ALL');
CALL sp_get_active_tickets();
CALL sp_get_customers();

SELECT fn_CheckSubscriptionStatus('ABC-1234') AS juan_status;
SELECT fn_CheckSubscriptionStatus('VAN-9012') AS pedro_status;
SELECT fn_CalculateParkingFee('Car', DATE_SUB(NOW(), INTERVAL 3 HOUR), NOW(), 0) AS walkin_car_3hrs_fee;
