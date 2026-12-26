// SPDX-License-Identifier: MIT
import wordmark from "../../docs/brand/keira-light.svg";
import { respond } from "./links.mjs";

export default {
  fetch(request) {
    return respond(request, wordmark);
  },
};
