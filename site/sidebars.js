// SPDX-License-Identifier: GPL-3.0-or-later
// The documents themselves come from the repository (scripts/sync-docs.mjs).
export default {
  docs: [
    { type: 'category', label: 'Using Carryseed', collapsible: false, items: ['user-guide', 'known-issues', 'mac-app'] },
    { type: 'category', label: 'Building & developing', items: ['build', 'development', 'building', 'abi-tests'] },
    { type: 'category', label: 'How it works', items: ['architecture', 'mac-gpu', 'metal-backend'] },
    { type: 'category', label: 'Project', items: ['contributing', 'trademarks'] },
  ],
};
