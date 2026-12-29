console.log(JSON.stringify({
  service: "node-api",
  status: "ok",
  port: process.env.PORT || "8080",
  env: process.env.NODE_ENV || "production",
  container: process.env.VESSEL_CONTAINER_ID || "local",
}));
