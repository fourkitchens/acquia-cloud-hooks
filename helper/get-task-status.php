<?php
// Prints the current status of the task whose API response is saved in the
// given JSON file, e.g. "in-progress", "completed" or "failed". Prints nothing
// when the file or the notification can't be read.
$acli = getenv('ACLI_COMMAND') ? getenv('ACLI_COMMAND') : "../../vendor/bin/acli -n";
if (isset($argc)) {
  if (isset($argv[1]) && is_readable($argv[1])) {
    $json = json_decode((string) file_get_contents($argv[1]), TRUE);
    if (!empty($json['_links']['notification']['href'])) {
      $notification_id = basename($json['_links']['notification']['href']);
      $notification_json = shell_exec($acli . ' api:notifications:find ' . escapeshellarg($notification_id));
      $notification = json_decode((string) $notification_json, TRUE);
      if (is_array($notification) && !empty($notification['status'])) {
        echo $notification['status'];
      }
    }
  }
}
