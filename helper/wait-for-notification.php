<?php
// Exits non-zero unless the task reports "completed", so callers can refuse to
// build on top of a copy that is still running or never started.
$max_timeout = getenv('ACLI_MAX_TIMEOUT') ? getenv('ACLI_MAX_TIMEOUT') : 600;
$delay = getenv('ACLI_DELAY') ? getenv('ACLI_DELAY') : 15;
$acli = getenv('ACLI_COMMAND') ? getenv('ACLI_COMMAND') : "../../vendor/bin/acli -n";
if (isset($argc)) {
  if (isset($argv[1])) {
    $message = 'Some Task';
    $json_filename = $argv[1];
    $json = json_decode((string) @file_get_contents($json_filename), TRUE);
    if (empty($json['_links']['notification']['href'])) {
      echo "No notification was returned for the task; it may not have started.\n";
      exit(1);
    }
    $notification_id = basename($json['_links']['notification']['href']);
    $message = $json['message'] ?? $message;
    $start = time();
    $status = NULL;
    do {
      sleep($delay);
      $notification_json = shell_exec($acli . ' api:notifications:find ' . escapeshellarg($notification_id));
      $notification = json_decode((string) $notification_json, TRUE);
      // A transient API error returns no JSON; keep polling instead of
      // treating it as a status.
      if (!is_array($notification)) {
        echo "Task: " . $message . "\nCould not read the notification; retrying.\n";
        continue;
      }
      $status = $notification['status'] ?? NULL;
      echo "Task: " . $message . "\nProgress: " . ($notification['progress'] ?? '') . "% Status: " . $status . "\n";
      if ($status === 'failed') {
        echo "Task failed!!!\n";
        exit(1);
      }
    } while ($status !== 'completed' && time() <= ($start + $max_timeout));
    if ($status !== 'completed') {
      echo "Max Timeout Reached!!!\n";
      exit(1);
    }
  }
}
