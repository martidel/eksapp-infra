// Cabeceras de seguridad de las páginas que arma Nuxt (hallazgos de ZAP en la etapa 10).
// El ALB agrega HSTS, CSP, X-Frame-Options y nosniff; estas solo se pueden poner desde la app.
export default defineNitroPlugin((nitroApp) => {
  nitroApp.hooks.hook('render:response', (response) => {
    delete response.headers['x-powered-by']
    response.headers['permissions-policy'] = 'camera=(), microphone=(), geolocation=(), payment=()'
    response.headers['cross-origin-opener-policy'] = 'same-origin'
    response.headers['cross-origin-resource-policy'] = 'same-origin'
  })
})
