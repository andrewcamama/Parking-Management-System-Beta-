// Show a feedback banner (success, warning, or error)
function showMessage(type, text) {
  const box = document.getElementById('message-box');
  if (!box) return;

  if (!text) {
    box.style.display = 'none';
    box.textContent = '';
    return;
  }

  box.className = 'message-box msg-' + type;
  box.textContent = text;
  box.style.display = 'block';
}

// Hide the feedback banner
function clearMessage() {
  showMessage('', '');
}

// Turn technical database errors into plain words for users
function formatFriendlyError(raw) {
  if (!raw) return 'Something went wrong. Please try again.';
  const text = String(raw);

  if (text.includes('ECONNREFUSED') || text.includes('ETIMEDOUT')) {
    return 'Cannot reach the database. Please make sure MySQL is running.';
  }
  if (text.includes('Access denied')) {
    return 'Database login failed. Please check the .env database password.';
  }
  if (text.includes('ER_DUP_ENTRY')) {
    return 'This record already exists. Please use a different plate number.';
  }
  if (text.includes('Unknown database')) {
    return 'Parking database not found. Please run parking_system.sql first.';
  }

  return text;
}

// Call backend API and return { success, message, data }
async function apiRequest(url, options = {}) {
  try {
    const response = await fetch(url, {
      headers: { 'Content-Type': 'application/json' },
      ...options
    });

    const result = await response.json();
    return {
      success: Boolean(result.success),
      message: result.success ? (result.message || '') : formatFriendlyError(result.message),
      data: result.data ?? null
    };
  } catch (err) {
    return {
      success: false,
      message: 'Cannot connect to the server. Make sure app.js is running.',
      data: null
    };
  }
}

// Check plate format (letters/numbers, 3 to 15 characters, e.g. ABC 1234 or ABC-1234)
function isValidPlate(plate) {
  const cleaned = (plate || '').trim();
  return /^[A-Za-z0-9][A-Za-z0-9 -]{1,13}[A-Za-z0-9]$/.test(cleaned);
}

// Disable a button and show a loading label while waiting for backend
function setButtonLoading(button, isLoading, loadingLabel) {
  if (!button) return;
  if (isLoading) {
    button.dataset.originalText = button.textContent;
    button.textContent = loadingLabel || 'Loading...';
    button.disabled = true;
  } else {
    button.textContent = button.dataset.originalText || button.textContent;
    button.disabled = false;
  }
}

// Format SQL timestamps into readable local date and time
function formatDateTime(value) {
  if (!value) return '-';
  return new Date(value).toLocaleString();
}

// Escape text before inserting into HTML
function escapeHtml(text) {
  const div = document.createElement('div');
  div.textContent = text ?? '';
  return div.innerHTML;
}
