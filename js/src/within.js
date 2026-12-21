/** The result of a promise, or a TimeoutError if it takes too long. Browsers leave some promises open for ever. */
export const within = (ms, promise) => {
  let timer;
  const late = new Promise((_, no) => (timer = setTimeout(() => no(new DOMException("no answer", "TimeoutError")), ms)));
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
};
