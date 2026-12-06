-- 형식 예시. 실제 파일(src/local_config.lua)은 tools/gen_local_config.py 로 만든다.
return {
  api_url = "https://example.invalid/prod/openapi/v2/api",
  client_id = "0123456789abcdef",
  device_id = "BASE64-AES-OF-CLIENT-ID==",
  app_version = "0.0.0",
  ui_version = "0.0.0",
}
