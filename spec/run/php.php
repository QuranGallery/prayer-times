<?php
/*
 * Checks drop-in/PrayerTimes.php against spec/cases.json. Usage: php spec/run/php.php
 * Prints each failure (the first 20), then a summary line, and exits 1 on any failure.
 */

error_reporting(E_ALL);
set_error_handler(function ($severity, $message, $file, $line) {
    if (!(error_reporting() & $severity)) {
        return false;
    }
    throw new ErrorException($message, 0, $severity, $file, $line);
});

require_once __DIR__ . '/../../drop-in/PrayerTimes.php';

use QuranGallery\PrayerTimes;

$utc = new DateTimeZone('UTC');
$cases = json_decode(file_get_contents(__DIR__ . '/../cases.json'), true);
$failures = [];
$total = 0;

/** Two instants are the same, or both are absent. */
function sameInstant(?DateTimeInterface $a, ?DateTimeInterface $b): bool
{
    if ($a === null || $b === null) {
        return $a === $b;
    }
    return (int) $a->format('U') === (int) $b->format('U') && $a->format('u') === $b->format('u');
}

foreach ($cases['times'] as [$options, $expected]) {
    $total++;
    try {
        $t = PrayerTimes::times($options);
        // The cases count minutes from UTC midnight of the local date.
        $midnight = (new DateTimeImmutable($t['date'] . ' 00:00:00', $utc))->getTimestamp();
        foreach ($expected as $name => $minutes) {
            $at = $t[$name];
            $got = $at === null ? null : ((int) $at->format('U') - $midnight + (int) $at->format('u') / 1e6) / 60;
            if (($got === null) !== ($minutes === null) || ($got !== null && abs($got - $minutes) > 1e-4)) {
                $failures[] = json_encode($options) . " $name: expected " . json_encode($minutes)
                    . ', got ' . json_encode($got);
            }
        }
    } catch (Throwable $e) {
        $failures[] = json_encode($options) . ': ' . get_class($e) . ': ' . $e->getMessage();
    }
}

foreach ($cases['now'] as [$options, $instant, $current, $following, $at]) {
    $total++;
    try {
        $n = PrayerTimes::now($options, new DateTimeImmutable($instant, $utc));
        $expectedAt = $at === null ? null : new DateTimeImmutable($at, $utc);
        if ($n['current'] !== $current || $n['next'] !== $following || !sameInstant($n['nextAt'], $expectedAt)) {
            $failures[] = json_encode($options) . " at $instant: expected "
                . json_encode([$current, $following, $at]) . ', got '
                . json_encode([$n['current'], $n['next'], $n['nextAt'] === null ? null : $n['nextAt']->format('c')]);
        }
    } catch (Throwable $e) {
        $failures[] = json_encode($options) . " at $instant: " . get_class($e) . ': ' . $e->getMessage();
    }
}

foreach (['night' => ['firstThird', 'midnight', 'lastThird', 'lastSixth'], 'day' => ['quarter', 'middle']] as $kind => $names) {
    foreach ($cases[$kind] as $row) {
        $total++;
        $options = array_shift($row);
        try {
            $parts = $kind === 'night' ? PrayerTimes::nightParts($options) : PrayerTimes::dayParts($options);
            $midnight = (new DateTimeImmutable($options['date'] . ' 00:00:00', $utc))->getTimestamp();
            foreach (array_combine($names, $row) as $name => $minutes) {
                $got = $parts[$name] === null ? null : ((int) $parts[$name]->format('U') - $midnight) / 60;
                if ($got != $minutes || ($got === null) !== ($minutes === null)) {
                    $failures[] = "$kind " . json_encode($options) . " $name: expected " . json_encode($minutes) . ', got ' . json_encode($got);
                }
            }
        } catch (Throwable $e) {
            $failures[] = "$kind " . json_encode($options) . ': ' . get_class($e) . ': ' . $e->getMessage();
        }
    }
}

foreach ($cases['qibla'] as [$lat, $lng, $degrees]) {
    $total++;
    try {
        $got = PrayerTimes::qibla($lat, $lng);
        if (abs($got - $degrees) > 1e-5) {
            $failures[] = "qibla $lat $lng: expected $degrees, got $got";
        }
    } catch (Throwable $e) {
        $failures[] = "qibla $lat $lng: " . get_class($e) . ': ' . $e->getMessage();
    }
}

// Only PHP and JavaScript take options by name without a check of the language itself.
$cases['invalid'][] = ['adjustment' => ['dhuhr' => 2]];
foreach ($cases['invalid'] as $bad) {
    $total++;
    try {
        PrayerTimes::times(array_merge($cases['valid'], $bad));
        $failures[] = 'accepted ' . json_encode($bad);
    } catch (InvalidArgumentException $e) {
        // Refused with an argument error naming the option, as the spec asks.
    } catch (Throwable $e) {
        $failures[] = 'wrong error for ' . json_encode($bad) . ': ' . get_class($e) . ': ' . $e->getMessage();
    }
}

if ($failures) {
    echo implode("\n", array_slice($failures, 0, 20)), "\n";
}
echo 'php: ', $total, ' cases, ', count($failures), " failures\n";
exit($failures ? 1 : 0);
