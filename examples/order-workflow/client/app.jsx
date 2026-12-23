import React from 'react';
import {createRoot, hydrateRoot} from 'react-dom/client';
import {createInertiaApp} from '@inertiajs/react';
import Order from './Order.jsx';

createInertiaApp({
  resolve(name) {
    if (name === 'Orders/Show') return Order;
    throw new Error('Unknown page');
  },
  setup({el, App, props}) {
    const app = <App {...props}/>;
    if (el.hasChildNodes()) hydrateRoot(el, app);
    else createRoot(el).render(app);
  },
});
