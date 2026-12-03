//! Complete FastAPI / Starlette / IANA HTTP status code constants (`u16`),
//! WebSocket close codes, short aliases, reason phrases, and status class helpers.

// ============================================================================
// 1xx Informational
// ============================================================================
pub const HTTP_100_CONTINUE: u16 = 100;
pub const HTTP_101_SWITCHING_PROTOCOLS: u16 = 101;
pub const HTTP_102_PROCESSING: u16 = 102;
pub const HTTP_103_EARLY_HINTS: u16 = 103;

// ============================================================================
// 2xx Success
// ============================================================================
pub const HTTP_200_OK: u16 = 200;
pub const HTTP_201_CREATED: u16 = 201;
pub const HTTP_202_ACCEPTED: u16 = 202;
pub const HTTP_203_NON_AUTHORITATIVE_INFORMATION: u16 = 203;
pub const HTTP_204_NO_CONTENT: u16 = 204;
pub const HTTP_205_RESET_CONTENT: u16 = 205;
pub const HTTP_206_PARTIAL_CONTENT: u16 = 206;
pub const HTTP_207_MULTI_STATUS: u16 = 207;
pub const HTTP_208_ALREADY_REPORTED: u16 = 208;
pub const HTTP_226_IM_USED: u16 = 226;

// ============================================================================
// 3xx Redirection
// ============================================================================
pub const HTTP_300_MULTIPLE_CHOICES: u16 = 300;
pub const HTTP_301_MOVED_PERMANENTLY: u16 = 301;
pub const HTTP_302_FOUND: u16 = 302;
pub const HTTP_303_SEE_OTHER: u16 = 303;
pub const HTTP_304_NOT_MODIFIED: u16 = 304;
pub const HTTP_305_USE_PROXY: u16 = 305;
pub const HTTP_307_TEMPORARY_REDIRECT: u16 = 307;
pub const HTTP_308_PERMANENT_REDIRECT: u16 = 308;

// ============================================================================
// 4xx Client Errors
// ============================================================================
pub const HTTP_400_BAD_REQUEST: u16 = 400;
pub const HTTP_401_UNAUTHORIZED: u16 = 401;
pub const HTTP_402_PAYMENT_REQUIRED: u16 = 402;
pub const HTTP_403_FORBIDDEN: u16 = 403;
pub const HTTP_404_NOT_FOUND: u16 = 404;
pub const HTTP_405_METHOD_NOT_ALLOWED: u16 = 405;
pub const HTTP_406_NOT_ACCEPTABLE: u16 = 406;
pub const HTTP_407_PROXY_AUTHENTICATION_REQUIRED: u16 = 407;
pub const HTTP_408_REQUEST_TIMEOUT: u16 = 408;
pub const HTTP_409_CONFLICT: u16 = 409;
pub const HTTP_410_GONE: u16 = 410;
pub const HTTP_411_LENGTH_REQUIRED: u16 = 411;
pub const HTTP_412_PRECONDITION_FAILED: u16 = 412;
pub const HTTP_413_CONTENT_TOO_LARGE: u16 = 413;
pub const HTTP_413_REQUEST_ENTITY_TOO_LARGE: u16 = 413;
pub const HTTP_414_URI_TOO_LONG: u16 = 414;
pub const HTTP_415_UNSUPPORTED_MEDIA_TYPE: u16 = 415;
pub const HTTP_416_RANGE_NOT_SATISFIABLE: u16 = 416;
pub const HTTP_417_EXPECTATION_FAILED: u16 = 417;
pub const HTTP_418_IM_A_TEAPOT: u16 = 418;
pub const HTTP_421_MISDIRECTED_REQUEST: u16 = 421;
pub const HTTP_422_UNPROCESSABLE_ENTITY: u16 = 422;
pub const HTTP_422_UNPROCESSABLE_CONTENT: u16 = 422;
pub const HTTP_423_LOCKED: u16 = 423;
pub const HTTP_424_FAILED_DEPENDENCY: u16 = 424;
pub const HTTP_425_TOO_EARLY: u16 = 425;
pub const HTTP_426_UPGRADE_REQUIRED: u16 = 426;
pub const HTTP_428_PRECONDITION_REQUIRED: u16 = 428;
pub const HTTP_429_TOO_MANY_REQUESTS: u16 = 429;
pub const HTTP_431_REQUEST_HEADER_FIELDS_TOO_LARGE: u16 = 431;
pub const HTTP_451_UNAVAILABLE_FOR_LEGAL_REASONS: u16 = 451;

// ============================================================================
// 5xx Server Errors
// ============================================================================
pub const HTTP_500_INTERNAL_SERVER_ERROR: u16 = 500;
pub const HTTP_501_NOT_IMPLEMENTED: u16 = 501;
pub const HTTP_502_BAD_GATEWAY: u16 = 502;
pub const HTTP_503_SERVICE_UNAVAILABLE: u16 = 503;
pub const HTTP_504_GATEWAY_TIMEOUT: u16 = 504;
pub const HTTP_505_HTTP_VERSION_NOT_SUPPORTED: u16 = 505;
pub const HTTP_506_VARIANT_ALSO_NEGOTIATES: u16 = 506;
pub const HTTP_507_INSUFFICIENT_STORAGE: u16 = 507;
pub const HTTP_508_LOOP_DETECTED: u16 = 508;
pub const HTTP_510_NOT_EXTENDED: u16 = 510;
pub const HTTP_511_NETWORK_AUTHENTICATION_REQUIRED: u16 = 511;

// ============================================================================
// WebSocket Close Codes (RFC 6455, matching FastAPI/Starlette)
// ============================================================================
pub const WS_1000_NORMAL_CLOSURE: u16 = 1000;
pub const WS_1001_GOING_AWAY: u16 = 1001;
pub const WS_1002_PROTOCOL_ERROR: u16 = 1002;
pub const WS_1003_UNSUPPORTED_DATA: u16 = 1003;
pub const WS_1005_NO_STATUS_RCVD: u16 = 1005;
pub const WS_1006_ABNORMAL_CLOSURE: u16 = 1006;
pub const WS_1007_INVALID_FRAME_PAYLOAD_DATA: u16 = 1007;
pub const WS_1008_POLICY_VIOLATION: u16 = 1008;
pub const WS_1009_MESSAGE_TOO_BIG: u16 = 1009;
pub const WS_1010_MANDATORY_EXT: u16 = 1010;
pub const WS_1011_INTERNAL_ERROR: u16 = 1011;
pub const WS_1012_SERVICE_RESTART: u16 = 1012;
pub const WS_1013_TRY_AGAIN_LATER: u16 = 1013;
pub const WS_1014_BAD_GATEWAY: u16 = 1014;
pub const WS_1015_TLS_HANDSHAKE: u16 = 1015;

// ============================================================================
// Short Aliases
// ============================================================================
pub const CONTINUE = HTTP_100_CONTINUE;
pub const SWITCHING_PROTOCOLS = HTTP_101_SWITCHING_PROTOCOLS;
pub const PROCESSING = HTTP_102_PROCESSING;
pub const EARLY_HINTS = HTTP_103_EARLY_HINTS;

pub const OK = HTTP_200_OK;
pub const CREATED = HTTP_201_CREATED;
pub const ACCEPTED = HTTP_202_ACCEPTED;
pub const NON_AUTHORITATIVE_INFORMATION = HTTP_203_NON_AUTHORITATIVE_INFORMATION;
pub const NO_CONTENT = HTTP_204_NO_CONTENT;
pub const RESET_CONTENT = HTTP_205_RESET_CONTENT;
pub const PARTIAL_CONTENT = HTTP_206_PARTIAL_CONTENT;
pub const MULTI_STATUS = HTTP_207_MULTI_STATUS;
pub const ALREADY_REPORTED = HTTP_208_ALREADY_REPORTED;
pub const IM_USED = HTTP_226_IM_USED;

pub const MULTIPLE_CHOICES = HTTP_300_MULTIPLE_CHOICES;
pub const MOVED_PERMANENTLY = HTTP_301_MOVED_PERMANENTLY;
pub const FOUND = HTTP_302_FOUND;
pub const SEE_OTHER = HTTP_303_SEE_OTHER;
pub const NOT_MODIFIED = HTTP_304_NOT_MODIFIED;
pub const USE_PROXY = HTTP_305_USE_PROXY;
pub const TEMPORARY_REDIRECT = HTTP_307_TEMPORARY_REDIRECT;
pub const PERMANENT_REDIRECT = HTTP_308_PERMANENT_REDIRECT;

pub const BAD_REQUEST = HTTP_400_BAD_REQUEST;
pub const UNAUTHORIZED = HTTP_401_UNAUTHORIZED;
pub const PAYMENT_REQUIRED = HTTP_402_PAYMENT_REQUIRED;
pub const FORBIDDEN = HTTP_403_FORBIDDEN;
pub const NOT_FOUND = HTTP_404_NOT_FOUND;
pub const METHOD_NOT_ALLOWED = HTTP_405_METHOD_NOT_ALLOWED;
pub const NOT_ACCEPTABLE = HTTP_406_NOT_ACCEPTABLE;
pub const PROXY_AUTHENTICATION_REQUIRED = HTTP_407_PROXY_AUTHENTICATION_REQUIRED;
pub const REQUEST_TIMEOUT = HTTP_408_REQUEST_TIMEOUT;
pub const CONFLICT = HTTP_409_CONFLICT;
pub const GONE = HTTP_410_GONE;
pub const LENGTH_REQUIRED = HTTP_411_LENGTH_REQUIRED;
pub const PRECONDITION_FAILED = HTTP_412_PRECONDITION_FAILED;
pub const CONTENT_TOO_LARGE = HTTP_413_CONTENT_TOO_LARGE;
pub const URI_TOO_LONG = HTTP_414_URI_TOO_LONG;
pub const UNSUPPORTED_MEDIA_TYPE = HTTP_415_UNSUPPORTED_MEDIA_TYPE;
pub const RANGE_NOT_SATISFIABLE = HTTP_416_RANGE_NOT_SATISFIABLE;
pub const EXPECTATION_FAILED = HTTP_417_EXPECTATION_FAILED;
pub const IM_A_TEAPOT = HTTP_418_IM_A_TEAPOT;
pub const MISDIRECTED_REQUEST = HTTP_421_MISDIRECTED_REQUEST;
pub const UNPROCESSABLE_ENTITY = HTTP_422_UNPROCESSABLE_ENTITY;
pub const UNPROCESSABLE_CONTENT = HTTP_422_UNPROCESSABLE_CONTENT;
pub const LOCKED = HTTP_423_LOCKED;
pub const FAILED_DEPENDENCY = HTTP_424_FAILED_DEPENDENCY;
pub const TOO_EARLY = HTTP_425_TOO_EARLY;
pub const UPGRADE_REQUIRED = HTTP_426_UPGRADE_REQUIRED;
pub const PRECONDITION_REQUIRED = HTTP_428_PRECONDITION_REQUIRED;
pub const TOO_MANY_REQUESTS = HTTP_429_TOO_MANY_REQUESTS;
pub const REQUEST_HEADER_FIELDS_TOO_LARGE = HTTP_431_REQUEST_HEADER_FIELDS_TOO_LARGE;
pub const UNAVAILABLE_FOR_LEGAL_REASONS = HTTP_451_UNAVAILABLE_FOR_LEGAL_REASONS;

pub const INTERNAL_SERVER_ERROR = HTTP_500_INTERNAL_SERVER_ERROR;
pub const NOT_IMPLEMENTED = HTTP_501_NOT_IMPLEMENTED;
pub const BAD_GATEWAY = HTTP_502_BAD_GATEWAY;
pub const SERVICE_UNAVAILABLE = HTTP_503_SERVICE_UNAVAILABLE;
pub const GATEWAY_TIMEOUT = HTTP_504_GATEWAY_TIMEOUT;
pub const HTTP_VERSION_NOT_SUPPORTED = HTTP_505_HTTP_VERSION_NOT_SUPPORTED;
pub const VARIANT_ALSO_NEGOTIATES = HTTP_506_VARIANT_ALSO_NEGOTIATES;
pub const INSUFFICIENT_STORAGE = HTTP_507_INSUFFICIENT_STORAGE;
pub const LOOP_DETECTED = HTTP_508_LOOP_DETECTED;
pub const NOT_EXTENDED = HTTP_510_NOT_EXTENDED;
pub const NETWORK_AUTHENTICATION_REQUIRED = HTTP_511_NETWORK_AUTHENTICATION_REQUIRED;

// ============================================================================
// Status Helpers
// ============================================================================

pub fn isInformational(code: u16) bool {
    return code >= 100 and code <= 199;
}

pub fn isSuccess(code: u16) bool {
    return code >= 200 and code <= 299;
}

pub fn isRedirect(code: u16) bool {
    return code >= 300 and code <= 399;
}

pub fn isClientError(code: u16) bool {
    return code >= 400 and code <= 499;
}

pub fn isServerError(code: u16) bool {
    return code >= 500 and code <= 599;
}

pub fn isError(code: u16) bool {
    return code >= 400 and code <= 599;
}

/// Returns the standard IANA HTTP reason phrase for a status code.
pub fn defaultMessage(code: u16) []const u8 {
    return switch (code) {
        100 => "Continue",
        101 => "Switching Protocols",
        102 => "Processing",
        103 => "Early Hints",

        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        203 => "Non-Authoritative Information",
        204 => "No Content",
        205 => "Reset Content",
        206 => "Partial Content",
        207 => "Multi-Status",
        208 => "Already Reported",
        226 => "IM Used",

        300 => "Multiple Choices",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        305 => "Use Proxy",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",

        400 => "Bad Request",
        401 => "Unauthorized",
        402 => "Payment Required",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        406 => "Not Acceptable",
        407 => "Proxy Authentication Required",
        408 => "Request Timeout",
        409 => "Conflict",
        410 => "Gone",
        411 => "Length Required",
        412 => "Precondition Failed",
        413 => "Content Too Large",
        414 => "URI Too Long",
        415 => "Unsupported Media Type",
        416 => "Range Not Satisfiable",
        417 => "Expectation Failed",
        418 => "I'm a teapot",
        421 => "Misdirected Request",
        422 => "Unprocessable Content",
        423 => "Locked",
        424 => "Failed Dependency",
        425 => "Too Early",
        426 => "Upgrade Required",
        428 => "Precondition Required",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        451 => "Unavailable For Legal Reasons",

        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        505 => "HTTP Version Not Supported",
        506 => "Variant Also Negotiates",
        507 => "Insufficient Storage",
        508 => "Loop Detected",
        510 => "Not Extended",
        511 => "Network Authentication Required",

        else => "Error",
    };
}
