// Replace the names and supply a matching certificate and key in this directory.
return function(server) {
    server.https(443, {
        bind = "0.0.0.0",
        certificate = "fullchain.pem",
        privateKey = "privkey.pem"
    })
    server.proxy("logs.example.com", "http://localhost:8081")
    server.proxy("cloud.example.com", "http://localhost:8082")
}
