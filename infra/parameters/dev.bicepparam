using '../main.bicep'

param env = 'dev'
param sqlAdminLogin = 'feedbackadmin'
// sqlAdminPassword is passed at deploy time — never committed to source
// az deployment group create ... --parameters sqlAdminPassword=$SQL_PASSWORD
