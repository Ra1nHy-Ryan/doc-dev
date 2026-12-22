import { readFileSync } from 'node:fs';
import { count } from './count.mjs';

function main(path) {
  if (!path) {
    console.error('用法：node cli.mjs <文件>');
    return 1;
  }

  let text;
  try {
    text = readFileSync(path, 'utf8');
  } catch {
    console.error('无法读取日志文件。');
    return 1;
  }

  console.log(JSON.stringify(count(text)));
  return 0;
}

process.exitCode = main(process.argv[2]);
