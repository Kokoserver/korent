/// FastAPI-style HTTP status code constants (`u16`) with both verbose `HTTP_*` and short aliases.

// 2xx Success
pub const HTTP_200_OK: u16 = 200;
pub const HTTP_201_CREATED: u16 = 201;
pub const HTTP_202_ACCEPTED: u16 = 202;
pub const HTTP_204_NO_CONTENT: u16 = 204;

// 3xx Redirection
pub const HTTP_301_MOVED_PERMANENTLY: u16 = 301;
pub const HTTP_302_FOUND: u16 = 302;
pub const HTTP_304_NOT_MODIFIED: u16 = 304;
pub const HTTP_307_TEMPORARY_REDIRECT: u16 = 307;
pub const HTTP_308_PERMANENT_REDIRECT: u16 = 308;

// 4xx Client Errors
pub const HTTP_400_BAD_REQUEST: u16 = 400;
pub const HTTP_401_UNAUTHORIZED: u16 = 401;
pub const HTTP_402_PAYMENT_REQUIRED: u16 = 402;
pub const HTTP_403_FORBIDDEN: u16 = 403;
pub const HTTP_404_NOT_FOUND: u16 = 404;
pub const HTTP_405_METHOD_NOT_ALLOWED: u16 = 405;
pub const HTTP_409_CONFLICT: u16 = 409;
pub const HTTP_410_GONE: u16 = 410;
pub const HTTP_413_CONTENT_TOO_LARGE: u16 = 413;
pub const HTTP_415_UNSUPPORTED_MEDIA_TYPE: u16 = 415;
pub const HTTP_422_UNPROCESSABLE_ENTITY: u16 = 422;
pub const HTTP_429_TOO_MANY_REQUESTS: u16 = 429;

// 5xx Server Errors
pub const HTTP_500_INTERNAL_SERVER_ERROR: u16 = 500;
pub const HTTP_501_NOT_IMPLEMENTED: u16 = 501;
pub const HTTP_502_BAD_GATEWAY: u16 = 502;
pub const HTTP_503_SERVICE_UNAVAILABLE: u16 = 503;
pub const HTTP_504_GATEWAY_TIMEOUT: u16 = 504;

// Short aliases
pub const OK = HTTP_200_OK;
pub const CREATED = HTTP_201_CREATED;
pub const ACCEPTED = HTTP_202_ACCEPTED;
pub const NO_CONTENT = HTTP_204_NO_CONTENT;
pub const BAD_REQUEST = HTTP_400_BAD_REQUEST;
pub const UNAUTHORIZED = HTTP_401_UNAUTHORIZED;
pub const FORBIDDEN = HTTP_403_FORBIDDEN;
pub const NOT_FOUND = HTTP_404_NOT_FOUND;
pub const CONFLICT = HTTP_409_CONFLICT;
pub const UNPROCESSABLE_ENTITY = HTTP_422_UNPROCESSABLE_ENTITY;
pub const TOO_MANY_REQUESTS = HTTP_429_TOO_MANY_REQUESTS;
pub const INTERNAL_SERVER_ERROR = HTTP_500_INTERNAL_SERVER_ERROR;
pub const SERVICE_UNAVAILABLE = HTTP_503_SERVICE_UNAVAILABLE;

/// Returns the standard HTTP reason phrase for a status code.
pub fn defaultMessage(code: u16) []const u8 {
    return switch (code) {
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        402 => "Payment Required",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        409 => "Conflict",
        410 => "Gone",
        413 => "Content Too Large",
        415 => "Unsupported Media Type",
        422 => "Unprocessable Entity",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        else => "Error",
    };
}
