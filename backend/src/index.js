'use strict';

require('dotenv').config();
const { createApp } = require('./app');

const PORT = Number(process.env.PORT || 3000);
const app = createApp();

app.listen(PORT, '0.0.0.0', () => {
  console.log(`FieldSync backend listening on http://0.0.0.0:${PORT}`);
});
