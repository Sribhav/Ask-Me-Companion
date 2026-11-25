#!/usr/bin/env node

import { readFile } from "node:fs/promises";
import process from "node:process";

const envPath = process.argv[2] ?? ".env.development.local";
const fileValues = parseEnv(await readFile(envPath, "utf8"));
const config = { ...fileValues, ...process.env };

const required = [
    "SUPABASE_URL",
    "SUPABASE_ANON_KEY",
    "SUPABASE_SERVICE_ROLE_KEY",
    "MAGGIE_EMAIL",
    "MAGGIE_PASSWORD",
    "MAGGIE_DEVICE_IDENTIFIER_HASH",
    "ERICA_EMAIL",
    "ERICA_PASSWORD",
    "RESIDENT_ID"
];

for (const key of required) {
    if (!config[key] || /^(your-|generate-|replace-)/.test(config[key])) {
        throw new Error(`${key} must be set to a non-placeholder value in ${envPath}.`);
    }
}

if (config.MAGGIE_PASSWORD.length < 16 || config.ERICA_PASSWORD.length < 16) {
    throw new Error("Development account passwords must each contain at least 16 characters.");
}
if (config.MAGGIE_PASSWORD === config.ERICA_PASSWORD) {
    throw new Error("Maggie and Erica must use different passwords.");
}
if (!/^[a-f0-9]{64}$/i.test(config.MAGGIE_DEVICE_IDENTIFIER_HASH)) {
    throw new Error("MAGGIE_DEVICE_IDENTIFIER_HASH must be a 64-character SHA-256 hex digest.");
}

const baseURL = config.SUPABASE_URL.replace(/\/$/, "");
const serviceHeaders = {
    apikey: config.SUPABASE_SERVICE_ROLE_KEY,
    Authorization: `Bearer ${config.SUPABASE_SERVICE_ROLE_KEY}`,
    "Content-Type": "application/json"
};

const maggie = await provisionUser({
    email: config.MAGGIE_EMAIL,
    password: config.MAGGIE_PASSWORD,
    displayName: "Maggie"
});
const erica = await provisionUser({
    email: config.ERICA_EMAIL,
    password: config.ERICA_PASSWORD,
    displayName: "Erica"
});

await upsert("user_profiles", "user_id", [
    { user_id: maggie.id, display_name: "Maggie", account_status: "active" },
    { user_id: erica.id, display_name: "Erica", account_status: "active" }
]);

await upsert("resident_access", "user_id,resident_id,access_role", [
    {
        user_id: maggie.id,
        resident_id: config.RESIDENT_ID,
        access_role: "resident_device",
        status: "active",
        capabilities: ["view_timeline"],
        accepted_at: new Date().toISOString(),
        suspended_at: null,
        suspension_reason: null,
        revoked_at: null,
        revocation_reason: null,
        expires_at: null
    },
    {
        user_id: erica.id,
        resident_id: config.RESIDENT_ID,
        access_role: "caregiver",
        status: "active",
        capabilities: [
            "view_timeline",
            "prepare_drafts",
            "confirm_information",
            "manage_help_requests"
        ],
        accepted_at: new Date().toISOString(),
        suspended_at: null,
        suspension_reason: null,
        revoked_at: null,
        revocation_reason: null,
        expires_at: null
    }
]);

await upsert("registered_devices", "device_identifier_hash", [{
    auth_user_id: maggie.id,
    resident_id: config.RESIDENT_ID,
    device_identifier_hash: config.MAGGIE_DEVICE_IDENTIFIER_HASH,
    platform: "ios",
    status: "active",
    revoked_at: null,
    last_seen_at: new Date().toISOString()
}]);

await revokeSessions(config.MAGGIE_EMAIL, config.MAGGIE_PASSWORD);
await revokeSessions(config.ERICA_EMAIL, config.ERICA_PASSWORD);

process.stdout.write("Development accounts provisioned and prior sessions revoked. Sign in again with the rotated credentials.\n");

async function provisionUser({ email, password, displayName }) {
    const normalizedEmail = email.trim().toLowerCase();
    const users = await adminRequest("/auth/v1/admin/users?page=1&per_page=1000");
    const existing = users.users.find(user => user.email?.toLowerCase() === normalizedEmail);
    const body = {
        email: normalizedEmail,
        password,
        email_confirm: true,
        user_metadata: { display_name: displayName },
        ban_duration: "none"
    };
    if (existing) {
        return adminRequest(`/auth/v1/admin/users/${existing.id}`, "PUT", body);
    }
    return adminRequest("/auth/v1/admin/users", "POST", body);
}

async function adminRequest(path, method = "GET", body) {
    const response = await fetch(`${baseURL}${path}`, {
        method,
        headers: serviceHeaders,
        body: body ? JSON.stringify(body) : undefined
    });
    if (!response.ok) {
        throw new Error(`Supabase Admin API failed (${response.status}) at ${path}.`);
    }
    return response.json();
}

async function upsert(table, conflictColumns, rows) {
    const response = await fetch(
        `${baseURL}/rest/v1/${table}?on_conflict=${encodeURIComponent(conflictColumns)}`,
        {
            method: "POST",
            headers: {
                ...serviceHeaders,
                Prefer: "resolution=merge-duplicates,return=minimal"
            },
            body: JSON.stringify(rows)
        }
    );
    if (!response.ok) {
        throw new Error(`Provisioning ${table} failed (${response.status}).`);
    }
}

async function revokeSessions(email, password) {
    const tokenResponse = await fetch(`${baseURL}/auth/v1/token?grant_type=password`, {
        method: "POST",
        headers: {
            apikey: config.SUPABASE_ANON_KEY,
            "Content-Type": "application/json"
        },
        body: JSON.stringify({ email, password })
    });
    const token = await tokenResponse.json().catch(() => ({}));
    if (!tokenResponse.ok) {
        const reason = token.error_code ?? token.code ?? token.msg ?? token.error ?? "unknown_auth_error";
        throw new Error(
            `Rotated credentials could not authenticate for ${redactEmail(email)} ` +
            `(${tokenResponse.status}, ${reason}).`
        );
    }
    const logoutResponse = await fetch(`${baseURL}/auth/v1/logout?scope=global`, {
        method: "POST",
        headers: {
            apikey: config.SUPABASE_ANON_KEY,
            Authorization: `Bearer ${token.access_token}`
        }
    });
    if (!logoutResponse.ok && logoutResponse.status !== 204) {
        throw new Error(`Global session revocation failed for ${redactEmail(email)}.`);
    }
}

function parseEnv(source) {
    return Object.fromEntries(
        source.split(/\r?\n/)
            .map(line => line.trim())
            .filter(line => line && !line.startsWith("#"))
            .map(line => {
                const separator = line.indexOf("=");
                if (separator < 1) {
                    throw new Error(`Invalid environment line: ${line}`);
                }
                const key = line.slice(0, separator).trim();
                let value = line.slice(separator + 1).trim();
                if ((value.startsWith('"') && value.endsWith('"')) ||
                    (value.startsWith("'") && value.endsWith("'"))) {
                    value = value.slice(1, -1);
                }
                return [key, value];
            })
    );
}

function redactEmail(email) {
    const [name, domain] = email.split("@");
    return `${name.slice(0, 1)}***@${domain ?? "invalid"}`;
}
