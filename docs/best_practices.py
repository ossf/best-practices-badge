#!/usr/bin/python3
# Download JSON data from www.bestpractices.dev and analyze it.

# Since the JSON data is paged, we simply download each page in turn.
# Downloaded pages are flushed to disk and analyzed one at a time.
# It stores downloaded results in a file; erase the file to force the
# program to re-download the data. Failed downloads leave projects.json.partial;
# only a complete download becomes projects.json.
# This example counts projects using the R programming language.
# Modify this example for whatever analysis you want to do.

# Copyright 2018, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

import os, sys, re, json, time, urllib
from urllib.request import urlopen
from http.client import IncompleteRead

# File for storing cached value
cached_filename = 'projects.json'

# This is the base URL for project data.
base_url = 'https://www.bestpractices.dev/' + cached_filename

# Retry transient failures on the same page, up to three attempts
def read_page(url):
    for attempt in range(3):
        try:
            with urlopen(url, timeout=60) as response:
                return json.loads(response.read())
        except urllib.error.HTTPError as error:
            if error.code not in (500, 502, 503, 504) or attempt == 2:
                raise
        except (urllib.error.URLError, TimeoutError, ConnectionError, IncompleteRead,
                json.JSONDecodeError):
            if attempt == 2:
                raise
        print('Retrying: %s' % url, file=sys.stderr)
        time.sleep(5)

# Retrieve paged JSON data, saving each page before yielding its projects
def retrieve_data(output):
    page_number = 1
    separator = ''
    output.write('[')
    while True:
        url = base_url + '?page=' + str(page_number)
        page_data = read_page(url)
        if (not isinstance(page_data, list) or
                not all(isinstance(project, dict) for project in page_data)):
            raise ValueError('Expected an array of project objects from %s' % url)
        print(page_number, file=sys.stderr)
        if len(page_data) == 0:
            break
        for project in page_data:
            output.write(separator)
            json.dump(project, output)
            separator = ', '
        output.flush()
        yield from page_data
        del page_data
        page_number += 1
        time.sleep(1) # Add delay to avoid hitting rate limits
    output.write(']')

# Load JSON data (from a file if possible, else it's retrieved and saved)
def load_data():
    if os.path.exists(cached_filename):
        print('Loading existing file: %s' % cached_filename, file=sys.stderr)
        with open(cached_filename, 'r') as f:
            yield from json.load(f)
    else:
        print('Retrieving data', file=sys.stderr)
        partial_filename = cached_filename + '.partial'
        with open(partial_filename, 'w') as f:
            yield from retrieve_data(f)
        # Save data into file so we don't need to retrieve later
        print('Saving data to file: %s' % cached_filename, file=sys.stderr)
        os.replace(partial_filename, cached_filename)

#
# Load the JSON data by calling load_data()
#

json_dataset = load_data()

# Count projects as they are read, without collecting them in memory.
project_count = 0

# Now do some sample analysis.  Example analysis:
# Count projects saying they use the R programming language.
re_split_list = re.compile(r' *, *')
r_projects = 0
for project in json_dataset:
    project_count += 1
    if project['implementation_languages']:
        langs = re.split(re_split_list, project['implementation_languages'])
        if 'R' in langs: r_projects += 1
print('Number of projects = ', project_count)
print('R projects =', r_projects)